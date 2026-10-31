-module(ftp_test_ffi).
-include_lib("public_key/include/public_key.hrl").
-export([loopback/2, with_root/1, tls_fixture/2, pasv_fixture/1, foreign_passive/1]).
loopback(Server, Client) ->
    {ok, {L, Port}} = ftp_transport_ffi:listen(0, true),
    Parent = self(), Ref = make_ref(),
    {Pid, Monitor} = spawn_monitor(fun() ->
        Result = try
            {ok, S} = ftp_transport_ffi:accept(L),
            try Server(S) after ftp_transport_ffi:close(S) end
        catch C:R -> {error, unicode:characters_to_binary(io_lib:format("~p:~p", [C,R]))} end,
        Parent ! {Ref, Result}
    end),
    try
        ClientResult = Client(Port),
        receive
            {Ref, {ok, _}} -> erlang:demonitor(Monitor, [flush]), ClientResult;
            {Ref, Error} -> erlang:demonitor(Monitor, [flush]), Error;
            {'DOWN', Monitor, process, Pid, Why} -> {error, unicode:characters_to_binary(io_lib:format("~p",[Why]))}
        after 6000 -> exit(Pid, kill), {error, <<"server timed out">>}
        end
    after ftp_transport_ffi:close_listener(L) end.

with_root(Test) ->
    Temp = case os:getenv("TMPDIR") of false -> <<"/var/tmp">>; Value -> unicode:characters_to_binary(Value) end,
    Base = filename:join(Temp, <<"gleam-ftp-test-", (integer_to_binary(erlang:system_time(nanosecond)))/binary>>),
    Root = filename:join(Base, <<"root">>),
    ok = file:make_dir(Base),
    ok = file:make_dir(Root),
    try
        ok = file:write_file(filename:join(Base, <<"secret">>), <<"outside">>),
        ok = file:make_dir(filename:join(Base, <<"outside">>)),
        ok = file:make_symlink(<<"../secret">>, filename:join(Root, <<"filelink">>)),
        ok = file:make_symlink(<<"../outside">>, filename:join(Root, <<"dirlink">>)),
        ok = file:make_link(filename:join(Base, <<"secret">>), filename:join(Root, <<"hardlink">>)),
        Result = Test(Root),
        {ok, <<"outside">>} = file:read_file(filename:join(Base, <<"secret">>)),
        Result
    after file:del_dir_r(Base) end.

tls_fixture(Explicit, Client) ->
    application:ensure_all_started(ssl),
    Chain = #{root => [{digest, sha256}, {key, {rsa, 2048, 65537}}], peer => [{digest, sha256}, {key, {rsa, 2048, 65537}},
        {extensions, [#'Extension'{extnID = ?'id-ce-subjectAltName',
            extnValue = [{dNSName, "localhost"}], critical = false}]}]},
    #{server_config := Server, client_config := Peer} = public_key:pkix_test_data(#{server_chain => Chain, client_chain => Chain}),
    Roots = proplists:get_value(cacerts, Peer),
    Options = [{cert, proplists:get_value(cert, Server)}, {key, proplists:get_value(key, Server)}],
    {ok, {L, Port}} = ftp_transport_ffi:listen(0, true),
    {Pid, Monitor} = spawn_monitor(fun() ->
        {ok, {tcp, Raw}} = ftp_transport_ffi:accept(L),
        try
            case Explicit of
                true ->
                    ok = gen_tcp:send(Raw, <<"220 Ready\r\n">>),
                    {ok, <<"AUTH TLS\r\n">>} = gen_tcp:recv(Raw, 0, 5000),
                    ok = gen_tcp:send(Raw, <<"234 Proceed\r\n">>);
                false -> ok
            end,
            case ssl:handshake(Raw, Options, 5000) of
                {ok, TLS} ->
                    case Explicit of false -> ssl:send(TLS, <<"220 Ready\r\n">>); true -> ok end,
                    try tls_commands(TLS, Options, none) after ssl:close(TLS) end;
                {error, _} -> ok
            end
        after gen_tcp:close(Raw) end
    end),
    try
        Result = Client(Port, Roots),
        receive {'DOWN', Monitor, process, Pid, normal} -> Result;
                {'DOWN', Monitor, process, Pid, Why} -> {error, unicode:characters_to_binary(io_lib:format("TLS fixture: ~p", [Why]))}
        after 6000 -> exit(Pid, kill), {error, <<"TLS fixture timed out">>}
        end
    after ftp_transport_ffi:close_listener(L) end.

tls_commands(TLS, Options, Data) ->
    case ssl:recv(TLS, 0, 5000) of
        {ok, <<"PBSZ 0\r\n">>} -> ssl:send(TLS, <<"200 PBSZ\r\n">>), tls_commands(TLS, Options, Data);
        {ok, <<"PROT P\r\n">>} -> ssl:send(TLS, <<"200 Private\r\n">>), tls_commands(TLS, Options, Data);
        {ok, <<"USER ", _/binary>>} -> ssl:send(TLS, <<"331 Password\r\n">>), tls_commands(TLS, Options, Data);
        {ok, <<"PASS ", _/binary>>} -> ssl:send(TLS, <<"230 Logged in\r\n">>), tls_commands(TLS, Options, Data);
        {ok, <<"TYPE I\r\n">>} -> ssl:send(TLS, <<"200 Binary\r\n">>), tls_commands(TLS, Options, Data);
        {ok, <<"EPSV\r\n">>} ->
            {ok, {L, Port}} = ftp_transport_ffi:listen(0, false),
            ssl:send(TLS, ["229 EPSV (|||", integer_to_list(Port), "|)\r\n"]),
            try tls_commands(TLS, Options, L) after gen_tcp:close(L) end;
        {ok, <<"RETR ", _/binary>>} when Data /= none ->
            {ok, Raw} = gen_tcp:accept(Data, 5000),
            ssl:send(TLS, <<"150 Data\r\n">>),
            {ok, Socket} = ssl:handshake(Raw, Options, 5000),
            ssl:send(Socket, <<"private-data">>), ssl:close(Socket),
            gen_tcp:close(Data),
            ssl:send(TLS, <<"226 Complete\r\n">>), tls_commands(TLS, Options, none);
        {ok, <<"STOR ", _/binary>>} when Data /= none ->
            {ok, Raw} = gen_tcp:accept(Data, 5000),
            ssl:send(TLS, <<"150 Data\r\n">>),
            {ok, Socket} = ssl:handshake(Raw, Options, 5000),
            {ok, <<"private-upload">>} = ssl:recv(Socket, 0, 5000),
            {error, closed} = ssl:recv(Socket, 0, 5000), ssl:close(Socket),
            gen_tcp:close(Data),
            ssl:send(TLS, <<"226 Complete\r\n">>), tls_commands(TLS, Options, none);
        {ok, <<"QUIT\r\n">>} -> ssl:send(TLS, <<"221 Bye\r\n">>);
        {error, closed} -> ok
    end.

pasv_fixture(Client) -> loopback(fun(S) ->
    {ok, nil} = ftp_transport_ffi:send(S, <<"220 Ready\r\n">>),
    {ok, <<"USER u\r\n">>} = ftp_transport_ffi:'receive'(S),
    ftp_transport_ffi:send(S, <<"331 Password\r\n">>),
    {ok, <<"PASS p\r\n">>} = ftp_transport_ffi:'receive'(S),
    ftp_transport_ffi:send(S, <<"230 Logged in\r\n">>),
    {ok, <<"EPSV\r\n">>} = ftp_transport_ffi:'receive'(S),
    ftp_transport_ffi:send(S, <<"502 Use PASV\r\n">>),
    {ok, <<"PASV\r\n">>} = ftp_transport_ffi:'receive'(S),
    {ok, {L, Port}} = ftp_transport_ffi:listen(0, false),
    try
        % A foreign advertised address must be ignored in favour of the control peer.
        ftp_transport_ffi:send(S, iolist_to_binary(["227 PASV (203,0,113,99,", integer_to_list(Port div 256), ",", integer_to_list(Port rem 256), ")\r\n"])),
        {ok, Data} = ftp_transport_ffi:accept_peer(L, S),
        {ok, <<"RETR /file\r\n">>} = ftp_transport_ffi:'receive'(S),
        ftp_transport_ffi:send(S, <<"150 Data\r\n">>),
        ftp_transport_ffi:send(Data, <<"fallback">>), ftp_transport_ffi:close(Data),
        ftp_transport_ffi:send(S, <<"226 Complete\r\n">>),
        {ok, <<"QUIT\r\n">>} = ftp_transport_ffi:'receive'(S),
        ftp_transport_ffi:send(S, <<"221 Bye\r\n">>)
    after ftp_transport_ffi:close_listener(L) end
end, Client).

foreign_passive(Control) ->
    {ok, {L, Port}} = ftp_transport_ffi:listen(0, false),
    try
        {ok, Foreign} = gen_tcp:connect({127,0,0,1}, Port, [binary, {active, false}, {ip, {127,0,0,2}}], 5000),
        try
            case ftp_transport_ffi:accept_peer(L, Control) of
                {error, <<"data peer differs from control peer">>} -> {ok, nil};
                {ok, S} -> ftp_transport_ffi:close(S), {error, <<"foreign passive peer accepted">>};
                Error -> Error
            end
        after gen_tcp:close(Foreign) end
    after ftp_transport_ffi:close_listener(L) end.
