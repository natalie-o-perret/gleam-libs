-module(sftp_test_ffi).
-export([loopback/2, with_temp/1, write_file/2, read_file/1, symlink/2, hardlink/2,
         subsystem/1, auth_policy/0, cleanup_on_error/1, key_policy/1,
         client_events/0, concurrent_rename/1, release_updated_state/0]).
normal(ok) -> {ok, nil};
normal({error, Why}) -> {error, atom_to_binary(Why)};
normal(Other) -> Other.
channel(Socket) ->
    {channel, fun(N) -> normal(gen_tcp:recv(Socket, N, 5000)) end,
              fun(Data) -> normal(gen_tcp:send(Socket, Data)) end}.
loopback(Server, Client) ->
    Options = [binary, {active, false}, {packet, raw}, {send_timeout, 5000}, {send_timeout_close, true}],
    {ok, L} = gen_tcp:listen(0, [{ip, {127,0,0,1}} | Options]),
    {ok, {_, Port}} = inet:sockname(L),
    Parent = self(), Ref = make_ref(),
    {Pid, Monitor} = spawn_monitor(fun() ->
        Result = try
            {ok, S} = gen_tcp:accept(L, 5000),
            try Server(channel(S)) after gen_tcp:close(S) end
        catch C:R -> {error, unicode:characters_to_binary(io_lib:format("~p:~p", [C,R]))} end,
        Parent ! {Ref, Result}
    end),
    try
        {ok, C} = gen_tcp:connect({127,0,0,1}, Port, Options, 5000),
        ClientResult = try Client(channel(C)) after gen_tcp:close(C) end,
        receive
            {Ref, {ok, _}} -> erlang:demonitor(Monitor, [flush]), ClientResult;
            {Ref, Error} -> erlang:demonitor(Monitor, [flush]), Error;
            {'DOWN', Monitor, process, Pid, Why} -> {error, unicode:characters_to_binary(io_lib:format("~p",[Why]))}
        after 6000 -> exit(Pid, kill), {error, <<"server timed out">>}
        end
    after gen_tcp:close(L) end.

with_temp(Fun) ->
    Temp = case os:getenv("TMPDIR") of false -> "/var/tmp"; Value -> Value end,
    Name = "gleam-sftp-" ++ os:getpid() ++ "-" ++
           integer_to_list(erlang:unique_integer([positive])),
    Root = unicode:characters_to_binary(filename:join(Temp, Name)),
    ok = file:make_dir(Root),
    try Fun(Root) after file:del_dir_r(Root) end.

write_file(Path, Data) -> ok = file:write_file(Path, Data), nil.
read_file(Path) -> file:read_file(Path).
symlink(Target, Link) -> ok = file:make_symlink(Target, Link), nil.
hardlink(Target, Link) -> ok = file:make_link(Target, Link), nil.

subsystem(Root) ->
    {ok, Initial} = sftp_ssh_subsystem:init([Root, 5000]),
    Ref = make_ref(), Self = self(),
    Send = fun(Data) -> Self ! {Ref, Data}, ok end,
    try
        {ok, S1} = sftp_ssh_subsystem:feed(<<0,0>>, Initial, Send),
        {ok, S2} = sftp_ssh_subsystem:feed(<<0,5,1,0,0,0,3>>, S1, Send),
        receive {Ref, <<0,0,0,5,2,3:32>>} -> ok after 100 -> error(no_version) end,
        {ok, Request} = gleam_sftp@request:encode(19, {mkdir, <<"/wire">>, {attributes, none, none, none, none, []}}),
        {ok, Wire} = gleam_sftp:encode(Request),
        {ok, S3} = sftp_ssh_subsystem:feed(<<Wire/binary, 0,0>>, S2, Send),
        receive {Ref, Reply} ->
            {ok, {Packet, <<>>}} = gleam_sftp:decode(Reply),
            {ok, {19, {status, 0, _, _}}} = gleam_sftp@response:decode(Packet)
        after 100 -> error(no_status) end,
        {error, _} = sftp_ssh_subsystem:feed(<<0,0>>, S3, Send),
        {error, _} = sftp_ssh_subsystem:feed(<<1:1>>, S2, Send),
        {error, _} = sftp_ssh_subsystem:feed(<<16777217:32>>, S2, Send),
        {error, S4} = sftp_ssh_subsystem:feed(Wire, S2, fun(_) -> {error, closed} end),
        sftp_ssh_subsystem:terminate(normal, S4),
        nil
    after sftp_ssh_subsystem:terminate(normal, Initial) end.

auth_policy() ->
    %% A mismatched user must be rejected before looking up keys.
    false = sftp_ssh_keys:is_auth_key(invalid_key, "other", [{key_cb_private, [{user, <<"allowed">>}]}]),
    {error, _} = sftp_ssh:listen({server_config, <<"127.0.0.1">>, 0, <<"/">>, <<"/">>, <<"/">>, <<"u">>, 5000}),
    {error, _} = sftp_ssh:connect({client_config, <<"invalid">>, 0, <<"u">>, <<"/">>, 5000}),
    nil.

key_policy(Root) ->
    {ok, _} = application:ensure_all_started(public_key),
    Private = public_key:generate_key({namedCurve, ed25519}),
    Public = ssh_file:extract_public_key(Private),
    Other = ssh_file:extract_public_key(public_key:generate_key({namedCurve, ed25519})),
    Options = [{user_dir, binary_to_list(Root)}, {key_cb_private, [{user, <<"allowed">>}]}],
    AuthFile = filename:join(Root, <<"authorized_keys">>),
    ok = file:write_file(AuthFile, ssh_file:encode([{Public, []}], auth_keys)),
    true = sftp_ssh_keys:is_auth_key(Public, "allowed", Options),
    false = sftp_ssh_keys:is_auth_key(Other, "allowed", Options),
    false = sftp_ssh_keys:is_auth_key(Public, "other", Options),
    %% Never silently ignore restrictions on an authorized_keys entry.
    ok = file:write_file(AuthFile, ssh_file:encode([{Public, [{options, ["from=\"127.0.0.1\""]}]}], auth_keys)),
    false = sftp_ssh_keys:is_auth_key(Public, "allowed", Options),
    ok = file:delete(AuthFile),
    ok = file:write_file(filename:join(Root, <<"authorized_keys2">>), ssh_file:encode([{Public, []}], auth_keys)),
    false = sftp_ssh_keys:is_auth_key(Public, "allowed", Options),
    Known = ssh_file:encode([{Public, [{hostnames, ["[fixture.invalid]:2222"]}]}], known_hosts),
    ok = file:write_file(filename:join(Root, <<"known_hosts">>), Known),
    true = ssh_file:is_host_key(Public, ["fixture.invalid"], 2222, 'ssh-ed25519', Options),
    false = ssh_file:is_host_key(Other, ["fixture.invalid"], 2222, 'ssh-ed25519', Options),
    false = ssh_file:is_host_key(Public, ["unknown.invalid"], 2222, 'ssh-ed25519', Options),
    nil.

cleanup_on_error(Root) ->
    {ok, Backend} = gleam_sftp@osfs:backend(Root),
    {backend, State, Dispatch, Release} = Backend,
    {Next, {handle, Id}} = Dispatch(State, {open, <<"/cleanup">>, 26, {attributes, none, none, none, none, []}}),
    erlang:put(cleanup_stage, 0),
    Read = fun(_) -> case erlang:get(cleanup_stage) of
        0 -> erlang:put(cleanup_stage, 1), {ok, <<5:32>>};
        1 -> erlang:put(cleanup_stage, 2), {ok, <<1,3:32>>};
        _ -> {error, <<"broken transport">>}
    end end,
    Channel = {channel, Read, fun(_) -> {ok, nil} end},
    {error, <<"broken transport">>} = gleam_sftp@backend:serve(Channel, {backend, Next, Dispatch, Release}),
    {file, Fd, _, _} = maps:get(Id, maps:get(handles, Next)),
    {error, _} = file:pread(Fd, 0, 1),
    erlang:erase(cleanup_stage),
    nil.

client_events() ->
    CM = self(),
    Pid = spawn(fun() -> sftp_ssh:client_loop(CM, 7, <<>>, 1000) end),
    Connection = {Pid, 1000},
    {channel, Read, Write} = sftp_ssh:channel(Connection),
    Pid ! {ssh_cm, CM, {data, 7, 0, <<1,2,3>>}},
    {ok, <<1,2>>} = Read(2),
    Pid ! {ssh_cm, CM, {data, 7, 0, <<4,5>>}},
    {ok, <<3,4,5>>} = Read(3),
    {error, _} = Write(<<1:1>>),
    {error, _} = Read(0),
    {ok, nil} = sftp_ssh:close(Connection),
    {error, <<"closed">>} = Read(1),
    P2 = spawn(fun() -> sftp_ssh:client_loop(CM, 7, <<>>, 100) end),
    {channel, Read2, _} = sftp_ssh:channel({P2, 100}),
    {error, <<"SSH read timed out">>} = Read2(1),
    P3 = spawn(fun() -> sftp_ssh:client_loop(CM, 7, <<>>, 1000) end),
    P3 ! {ssh_cm, CM, {eof, 7}},
    {channel, Read3, _} = sftp_ssh:channel({P3, 1000}),
    {error, <<"closed">>} = Read3(1),
    %% Consume receive-window casts emitted by the fixture.
    drain_casts(),
    nil.

drain_casts() -> receive {'$gen_cast', _} -> drain_casts() after 0 -> ok end.

release_updated_state() ->
    erlang:put(frames, [<<5:32>>, <<1,3:32>>, <<10:32>>, <<17,1:32,1:32,"/">>]),
    erlang:put(releases, []),
    Read = fun(N) ->
        [Bytes | Rest] = erlang:get(frames),
        N = byte_size(Bytes),
        erlang:put(frames, Rest),
        {ok, Bytes}
    end,
    Release = fun(N) -> erlang:put(releases, [N | erlang:get(releases)]), nil end,
    Dispatch = fun(N, _) -> {N + 1, {attrs, {attributes, none, none, {some, -1}, none, []}}} end,
    {error, _} = gleam_sftp@backend:serve({channel, Read, fun(_) -> {ok, nil} end},
                                         {backend, 0, Dispatch, Release}),
    [1] = erlang:erase(releases),
    [] = erlang:erase(frames),
    nil.

concurrent_rename(Root) ->
    ok = file:write_file(filename:join(Root, <<"one">>), <<1>>),
    ok = file:write_file(filename:join(Root, <<"two">>), <<2>>),
    Parent = self(), Ref = make_ref(),
    Workers = [spawn_monitor(fun() ->
        {ok, FS} = sftp_osfs:new(Root),
        Parent ! {Ref, self(), ready},
        receive go -> ok after 1000 -> error(no_go) end,
        {_, Reply} = sftp_osfs:handle(FS, {rename, From, <<"/winner">>}),
        Parent ! {Ref, Reply}
    end) || From <- [<<"/one">>, <<"/two">>]],
    lists:foreach(fun({Pid, _}) -> receive {Ref, Pid, ready} -> ok after 1000 -> error(no_ready) end end, Workers),
    lists:foreach(fun({Pid, _}) -> Pid ! go end, Workers),
    Replies = [receive {Ref, Reply} -> Reply after 5000 -> error(no_reply) end || _ <- Workers],
    1 = length([ok || {status, 0, _, _} <- Replies]),
    1 = length([error || {status, 4, _, _} <- Replies]),
    lists:foreach(fun({_, Mon}) -> erlang:demonitor(Mon, [flush]) end, Workers),
    {ok, [_, _]} = file:list_dir(Root),
    nil.
