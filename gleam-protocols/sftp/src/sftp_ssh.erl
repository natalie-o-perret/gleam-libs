-module(sftp_ssh).
-export([listen/1, stop/1, connect/1, channel/1, close/1, client_loop/4]).

normal(ok) -> {ok, nil};
normal({ok, _} = Value) -> Value;
normal(_) -> {error, <<"SSH operation failed">>}.

timeout(T) -> is_integer(T) andalso T >= 100 andalso T =< 600000.
port(P) -> is_integer(P) andalso P >= 1 andalso P =< 65535.
user(U) -> is_binary(U) andalso byte_size(U) > 0 andalso byte_size(U) =< 256
           andalso binary:match(U, <<0>>) =:= nomatch.
directory(P) ->
    case sftp_osfs:new(P) of {ok, _} -> true; _ -> false end.

listen({server_config, Bind, Port, Root, HostKeys, AuthKeys, User, Timeout}) ->
    try
        true = port(Port) andalso timeout(Timeout) andalso user(User),
        true = directory(Root) andalso directory(HostKeys) andalso directory(AuthKeys),
        true = filelib:is_regular(filename:join(AuthKeys, <<"authorized_keys">>)),
        {ok, Address} = inet:parse_address(binary_to_list(Bind)),
        {ok, _} = application:ensure_all_started(ssh),
        Options = [{system_dir, binary_to_list(HostKeys)},
                   {user_dir, binary_to_list(AuthKeys)},
                   {key_cb, {sftp_ssh_keys, [{user, User}]}},
                   {auth_methods, "publickey"}, {no_auth_needed, false},
                   {shell, disabled}, {exec, disabled}, {ssh_cli, no_cli},
                   {tcpip_tunnel_in, false}, {tcpip_tunnel_out, false},
                   {max_sessions, 32}, {max_channels, 1},
                   {max_initial_idle_time, Timeout}, {negotiation_timeout, Timeout},
                   {idle_time, Timeout},
                   {subsystems, [{"sftp", {sftp_ssh_subsystem, [Root, Timeout]}}]}],
        normal(ssh:daemon(Address, Port, Options))
    catch _:_ -> {error, <<"invalid SSH listener configuration or missing keys">>} end.

stop(Listener) -> normal(ssh:stop_daemon(Listener)).

connect({client_config, Host, Port, User, KeyDir, Timeout}) ->
    case port(Port) andalso timeout(Timeout) andalso user(User)
         andalso user(Host) andalso directory(KeyDir)
         andalso filelib:is_regular(filename:join(KeyDir, <<"known_hosts">>)) of
        false -> {error, <<"invalid SSH client configuration or missing known_hosts">>};
        true ->
            Owner = self(), Ref = make_ref(),
            {Pid, Mon} = spawn_monitor(fun() -> start_client(Owner, Ref, Host, Port, User, KeyDir, Timeout) end),
            receive
                {Ref, ok} -> erlang:demonitor(Mon, [flush]), {ok, {Pid, Timeout}};
                {Ref, error} -> erlang:demonitor(Mon, [flush]), {error, <<"SSH authentication or channel setup failed">>};
                {'DOWN', Mon, process, Pid, _} -> {error, <<"SSH client stopped">>}
            after Timeout + 100 -> Pid ! {cancel, Ref}, {error, <<"SSH connection timed out">>}
            end
    end.

start_client(Owner, Ref, Host, Port, User, KeyDir, Timeout) ->
    erlang:monitor(process, Owner),
    try
        Deadline = erlang:monotonic_time(millisecond) + Timeout,
        {ok, _} = application:ensure_all_started(ssh),
        Options = [{user, binary_to_list(User)}, {user_dir, binary_to_list(KeyDir)},
                   {auth_methods, "publickey"}, {user_interaction, false},
                   {silently_accept_hosts, false}, {save_accepted_host, false},
                   {connect_timeout, Timeout}, {idle_time, Timeout}],
        case ssh:connect(binary_to_list(Host), Port, Options, remaining(Deadline)) of
            {ok, CM} ->
                Worker = self(),
                spawn(fun() ->
                    Monitor = erlang:monitor(process, Worker),
                    receive {'DOWN', Monitor, process, Worker, _} -> ssh:close(CM) end
                end),
                try
                    {ok, Id} = ssh_connection:session_channel(CM, 131072, 32768, remaining(Deadline)),
                    success = ssh_connection:subsystem(CM, Id, "sftp", remaining(Deadline)),
                    receive {cancel, Ref} -> error(cancelled) after 0 -> ok end,
                    Owner ! {Ref, ok},
                    client_loop(CM, Id, <<>>, Timeout)
                after ssh:close(CM) end;
            _ -> Owner ! {Ref, error}
        end
    catch _:_ -> Owner ! {Ref, error} end.

remaining(Deadline) ->
    T = Deadline - erlang:monotonic_time(millisecond),
    case T > 0 of true -> T; false -> error(timeout) end.

channel(Connection) ->
    {channel, fun(N) -> call(Connection, {read, N}) end,
              fun(Data) -> call(Connection, {write, Data}) end}.

close(Connection) -> call(Connection, close).

call({Pid, Timeout}, Request) ->
    Ref = make_ref(), Mon = erlang:monitor(process, Pid),
    Pid ! {self(), Ref, Request},
    receive
        {Ref, Result} -> erlang:demonitor(Mon, [flush]), Result;
        {'DOWN', Mon, process, Pid, _} -> {error, <<"closed">>}
    after Timeout + 100 ->
        erlang:demonitor(Mon, [flush]), exit(Pid, kill), {error, <<"SSH channel timed out">>}
    end.

%% Internal owner-process stream driver, also used by raw event tests.
client_loop(CM, Id, Buffer, Timeout) ->
    receive
        {From, Ref, close} -> From ! {Ref, {ok, nil}};
        {From, Ref, {write, Data}} when is_binary(Data), byte_size(Data) =< 16777220 ->
            From ! {Ref, normal(ssh_connection:send(CM, Id, Data, Timeout))},
            client_loop(CM, Id, Buffer, Timeout);
        {From, Ref, {read, N}} when is_integer(N), N > 0, N =< 16777216 ->
            Deadline = erlang:monotonic_time(millisecond) + Timeout,
            case exact(CM, Id, Buffer, N, Deadline) of
                {ok, Data, Rest} -> From ! {Ref, {ok, Data}}, client_loop(CM, Id, Rest, Timeout);
                Error -> From ! {Ref, Error}
            end;
        {From, Ref, _} when is_pid(From), is_reference(Ref) ->
            From ! {Ref, {error, <<"invalid SSH channel request">>}}, client_loop(CM, Id, Buffer, Timeout);
        {ssh_cm, CM, {data, Id, 0, Data}} when byte_size(Buffer) + byte_size(Data) =< 16777220 ->
            ssh_connection:adjust_window(CM, Id, byte_size(Data)),
            client_loop(CM, Id, <<Buffer/binary, Data/binary>>, Timeout);
        {'DOWN', _, process, _, _} -> ok;
        {ssh_cm, CM, _} -> ok
    after Timeout -> ok
    end.

exact(_CM, _Id, Buffer, N, _) when byte_size(Buffer) >= N ->
    <<Data:N/binary, Rest/binary>> = Buffer,
    {ok, Data, Rest};
exact(CM, Id, Buffer, N, Deadline) ->
    Remaining = Deadline - erlang:monotonic_time(millisecond),
    case Remaining > 0 of
    false -> {error, <<"SSH read timed out">>};
    true ->
    receive
        {ssh_cm, CM, {data, Id, 0, Data}} when byte_size(Buffer) + byte_size(Data) =< 16777220 ->
            ssh_connection:adjust_window(CM, Id, byte_size(Data)),
            exact(CM, Id, <<Buffer/binary, Data/binary>>, N, Deadline);
        {ssh_cm, CM, _} -> {error, <<"closed">>};
        {'DOWN', _, process, _, _} -> {error, <<"closed">>}
    after Remaining -> {error, <<"SSH read timed out">>}
    end
    end.
