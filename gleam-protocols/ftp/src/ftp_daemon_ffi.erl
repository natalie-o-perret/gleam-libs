-module(ftp_daemon_ffi).
-include_lib("kernel/include/file.hrl").
-export([start/2, stop/1, port/1, listen_range/2, equal/2, arguments/0, read_config/1, wait/1, fail/1]).

listen_range(0, 0) -> ftp_transport_ffi:listen(0, false);
listen_range(Start, End) when Start >= 1024, End =< 65535, Start =< End ->
    case ftp_transport_ffi:listen(Start, false) of
        {ok, _} = Result -> Result;
        _ -> listen_range(Start + 1, End)
    end;
listen_range(_, _) -> {error, <<"no passive port available">>}.

start(Port, Serve) when Port >= 0, Port =< 65535 ->
    Parent = self(), Ref = make_ref(),
    {Pid, Monitor} = spawn_monitor(fun() ->
        process_flag(trap_exit, true),
        case ftp_transport_ffi:listen(Port, true) of
            {ok, {L, Actual}} ->
                Parent ! {Ref, {ok, {daemon, self(), Actual}}},
                accept_loop(L, Serve, []);
            Error -> Parent ! {Ref, Error}
        end
    end),
    receive
        {Ref, Result} -> erlang:demonitor(Monitor, [flush]), Result;
        {'DOWN', Monitor, process, Pid, _} -> {error, <<"daemon failed to start">>}
    after 6000 -> exit(Pid, kill), {error, <<"daemon startup timed out">>}
    end;
start(_, _) -> {error, <<"invalid port">>}.

accept_loop(L, Serve, Workers) ->
    receive
        stop ->
            lists:foreach(fun(Pid) -> exit(Pid, shutdown) end, Workers),
            gen_tcp:close(L);
        {'EXIT', Pid, _} -> accept_loop(L, Serve, lists:delete(Pid, Workers))
    after 0 ->
        case gen_tcp:accept(L, 1000) of
            {ok, S} when length(Workers) < 64 ->
                Worker = spawn_link(fun() ->
                    receive
                        {socket, S} ->
                            try Serve({tcp, S}) catch _:_ -> ok
                            after gen_tcp:close(S) end
                    end
                end),
                case gen_tcp:controlling_process(S, Worker) of
                    ok -> Worker ! {socket, S};
                    _ -> gen_tcp:close(S), exit(Worker, shutdown)
                end,
                accept_loop(L, Serve, [Worker | Workers]);
            {ok, S} -> gen_tcp:send(S, <<"421 Too many connections\r\n">>), gen_tcp:close(S), accept_loop(L, Serve, Workers);
            {error, timeout} -> accept_loop(L, Serve, Workers);
            _ -> exit(shutdown)
        end
    end.
stop({daemon, Pid, _}) ->
    Ref = monitor(process, Pid), Pid ! stop,
    receive {'DOWN', Ref, process, Pid, _} -> nil after 6000 -> erlang:demonitor(Ref, [flush]), nil end.
port({daemon, _, Port}) -> Port.
equal(A, B) -> crypto:hash_equals(crypto:hash(sha256, A), crypto:hash(sha256, B)).
arguments() -> [unicode:characters_to_binary(A) || A <- init:get_plain_arguments()].
read_config(Path) ->
    case file:read_file_info(Path) of
        {ok, #file_info{type = regular, size = Size}} when Size =< 1048576 ->
            case file:read_file(Path) of
                {ok, Bytes} -> case unicode:characters_to_binary(Bytes) of
                    B when is_binary(B) -> {ok, B};
                    _ -> {error, <<"configuration must be UTF-8">>}
                end;
                _ -> {error, <<"cannot read configuration">>}
            end;
        _ -> {error, <<"configuration missing or exceeds 1 MiB">>}
    end.
wait({daemon, Pid, _}) ->
    Ref = monitor(process, Pid),
    receive {'DOWN', Ref, process, Pid, _} -> nil end.
fail(Text) -> io:format(standard_error, "~s~n", [Text]), erlang:halt(1).
