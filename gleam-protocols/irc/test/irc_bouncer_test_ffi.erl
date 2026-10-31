-module(irc_bouncer_test_ffi).
-export([exercise/1]).

exercise(Credential) ->
    {ok, {UL, UP}} = irc_transport_ffi:listen(0),
    {ok, {DL, DP}} = irc_transport_ffi:listen(0), Parent = self(),
    {Source, SM} = spawn_monitor(fun() ->
        {ok, {tcp, S}} = irc_transport_ffi:accept(UL), Parent ! upstream_connected,
        try
            {message, [], none, <<"NICK">>, [<<"relay">>]} = recv(S),
            {message, [], none, <<"USER">>, [<<"relay">>, <<"0">>, <<"*">>, <<"Relay">>]} = recv(S),
            send(S, <<":test 001 relay :Welcome">>), send(S, <<"PING :keepalive">>),
            {message, [], none, <<"PONG">>, [<<"keepalive">>]} = recv(S),
            {message, [], none, <<"PRIVMSG">>, [<<"#chat">>, <<"hello">>]} = recv(S),
            send(S, <<":friend!u@h PRIVMSG relay :reply">>),
            {message, [], none, <<"QUIT">>, [<<"bye">>]} = recv(S),
            Parent ! source_ok
        after gen_tcp:close(S) end
    end),
    {Worker, WM} = spawn_monitor(fun() ->
        {ok, Socket} = irc_transport_ffi:accept(DL),
        Parent ! {relay_result, gleam_irc@bouncer:connect_and_serve(Socket, Credential, <<"127.0.0.1">>, UP, false)}
    end),
    try
        {ok, D} = gen_tcp:connect({127,0,0,1}, DP, [binary, {packet,line}, {active,false}], 2000),
        try
            send(D, <<"CAP LS 302">>), {message, _, _, <<"CAP">>, [<<"*">>, <<"LS">>, <<>>]} = recv(D),
            send(D, <<"PASS secret">>), send(D, <<"NICK relay">>), send(D, <<"USER relay 0 * :Relay">>),
            receive upstream_connected -> error(registered_before_cap_end) after 50 -> ok end,
            send(D, <<"CAP END">>), receive upstream_connected -> ok after 3000 -> error(no_upstream) end,
            {message, _, _, <<"001">>, _} = recv(D),
            send(D, <<"@+spoof=x :fake!x@y PRIVMSG #chat :hello">>),
            {message, _, _, <<"PRIVMSG">>, [<<"relay">>, <<"reply">>]} = recv(D),
            send(D, <<"PING local">>), {message, _, _, <<"PONG">>, [<<"local">>]} = recv(D),
            send(D, <<"QUIT bye">>),
            receive {relay_result, {ok, nil}} -> ok after 3000 -> error(relay_failed) end,
            receive source_ok -> ok after 3000 -> error(source_failed) end,
            wrong_password(DL, DP, UL, UP, Credential),
            {ok, nil}
        after gen_tcp:close(D) end
    catch Class:Reason:Stack -> {error, unicode:characters_to_binary(io_lib:format("~p:~p ~p", [Class, Reason, Stack]))}
    after
        gen_tcp:close(UL), gen_tcp:close(DL), exit(Source, shutdown), exit(Worker, shutdown),
        demonitor(SM, [flush]), demonitor(WM, [flush])
    end.

wrong_password(DL, DP, UL, UP, Credential) ->
    Parent = self(),
    Pid = spawn(fun() ->
        {ok, Socket} = irc_transport_ffi:accept(DL),
        Parent ! {denied, gleam_irc@bouncer:connect_and_serve(Socket, Credential, <<"127.0.0.1">>, UP, false)}
    end),
    try
        {ok, D} = gen_tcp:connect({127,0,0,1}, DP, [binary, {active,false}], 2000),
        send(D, <<"PASS incorrect">>),
        receive {denied, {error, <<"invalid local password">>}} -> ok after 3000 -> error(auth_bypass) end,
        {error, closed} = gen_tcp:recv(D, 0, 2000),
        {error, timeout} = gen_tcp:accept(UL, 50)
    after exit(Pid, shutdown) end.

recv(Socket) -> {ok, Line} = gen_tcp:recv(Socket, 0, 3000), {ok, Message} = gleam_irc:parse(Line), Message.
send(Socket, Line) -> ok = gen_tcp:send(Socket, [Line, <<"\r\n">>]).
