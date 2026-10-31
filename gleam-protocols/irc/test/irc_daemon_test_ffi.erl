-module(irc_daemon_test_ffi).
-export([exercise/1, fractional_write/0, unused_socket/0]).

unused_socket() -> {tcp, unused}.

fractional_write() -> irc_transport_ffi:send({tcp, unused}, <<1:1>>).

exercise(State) ->
    {ok, {Daemon, Port}} = gleam_irc@daemon:start(State, 0),
    try
        {ok, A} = connect(Port), {ok, B} = connect(Port), {ok, C} = connect(Port),
        try
            send(A, <<"CAP LS 302">>),
            {message, _, _, <<"CAP">>, [<<"*">>, <<"LS">>, Caps]} = command(A, <<"CAP">>),
            true = binary:match(Caps, <<"sasl">>) =/= nomatch,
            send(A, <<"CAP REQ :echo-message server-time multi-prefix batch away-notify">>),
            command(A, <<"CAP">>),
            send(A, <<"PASS wrong">>), command(A, <<"464">>),
            send(A, <<"PASS secret">>), send(A, <<"NICK alice">>), send(A, <<"USER alice 0 * :Alice">>),
            send(A, <<"PING pending">>), command(A, <<"PONG">>),
            send(A, <<"CAP END">>), command(A, <<"001">>),
            register_client(B, <<"bob">>),
            send(C, <<"CAP LS 302">>), command(C, <<"CAP">>),
            send(C, <<"CAP REQ :sasl">>), command(C, <<"CAP">>),
            send(C, <<"AUTHENTICATE PLAIN">>), command(C, <<"AUTHENTICATE">>),
            send(C, <<"AUTHENTICATE AHVzZXIAaW52YWxpZA==">>), command(C, <<"904">>),
            send(C, <<"AUTHENTICATE PLAIN">>), command(C, <<"AUTHENTICATE">>),
            Payload = base64:encode(<<0, "user", 0, "secret">>),
            send(C, <<"AUTHENTICATE ", Payload/binary>>), command(C, <<"903">>),
            send(C, <<"AUTHENTICATE PLAIN">>), command(C, <<"907">>),
            send(C, <<"NICK carol">>), send(C, <<"USER carol 0 * :Carol">>),
            send(C, <<"CAP END">>), command(C, <<"001">>),
            send(A, <<"JOIN #chat">>), command(A, <<"366">>),
            send(B, <<"JOIN #chat">>), command(B, <<"366">>), sync(A),
            send(B, <<"MODE #chat +m">>), command(B, <<"482">>),
            send(B, <<"TOPIC #chat :no">>), command(B, <<"482">>),
            send(A, <<"MODE #chat +m">>), command(A, <<"MODE">>), command(B, <<"MODE">>),
            send(B, <<"PRIVMSG #chat :blocked">>), command(B, <<"404">>),
            send(A, <<"MODE #chat +v bob">>), command(A, <<"MODE">>), command(B, <<"MODE">>),
            send(B, <<"PRIVMSG #chat :hello">>),
            {message, Tags, _, <<"PRIVMSG">>, [<<"#chat">>, <<"hello">>]} = command(A, <<"PRIVMSG">>),
            true = lists:keymember(<<"time">>, 1, Tags),
            send(A, <<"PRIVMSG bob :private">>),
            {message, [], _, <<"PRIVMSG">>, [<<"bob">>, <<"private">>]} = command(B, <<"PRIVMSG">>),
            {message, _, _, <<"PRIVMSG">>, [<<"bob">>, <<"private">>]} = command(A, <<"PRIVMSG">>),
            send(A, <<"CHATHISTORY LATEST #chat * 10">>),
            {message, _, _, <<"BATCH">>, [<<"+", Batch/binary>>, <<"chathistory">>, <<"#chat">>]} = command(A, <<"BATCH">>),
            {message, HistoryTags, _, <<"PRIVMSG">>, [<<"#chat">>, <<"hello">>]} = command(A, <<"PRIVMSG">>),
            {<<"batch">>, Batch} = lists:keyfind(<<"batch">>, 1, HistoryTags), command(A, <<"BATCH">>),
            send(C, <<"CHATHISTORY LATEST #chat * 10">>), command(C, <<"FAIL">>),
            send(A, <<"MODE #chat +ik secret-key">>), command(A, <<"MODE">>), command(A, <<"MODE">>), sync(B),
            send(C, <<"JOIN #chat wrong">>), command(C, <<"475">>),
            send(C, <<"JOIN #chat secret-key">>), command(C, <<"473">>),
            send(B, <<"INVITE carol #chat">>), command(B, <<"482">>),
            send(A, <<"INVITE carol #chat">>), command(A, <<"341">>), command(C, <<"INVITE">>),
            send(C, <<"JOIN #chat secret-key">>), command(C, <<"366">>), sync(A), sync(B),
            send(B, <<"NICK robert">>),
            {message, _, {some, {prefix, <<"bob">>, _, _}}, <<"NICK">>, [<<"robert">>]} = command(A, <<"NICK">>),
            command(B, <<"NICK">>), command(C, <<"NICK">>),
            send(A, <<"WHOIS robert">>), command(A, <<"311">>), command(A, <<"318">>),
            send(A, <<"PRIVMSG robert :renamed">>), command(B, <<"PRIVMSG">>), command(A, <<"PRIVMSG">>),
            send(B, <<"QUIT :bye">>), command(A, <<"QUIT">>), command(C, <<"QUIT">>),
            {error, closed} = gen_tcp:recv(B, 0, 2000),
            send(A, <<"MODE #chat +b carol!*@*">>), command(A, <<"MODE">>), command(C, <<"MODE">>),
            send(A, <<"KICK #chat carol :bye">>), command(A, <<"KICK">>), command(C, <<"KICK">>),
            send(C, <<"JOIN #chat secret-key">>), command(C, <<"474">>),
            send(C, <<"PING alive">>), command(C, <<"PONG">>),
            send(A, <<"OPER admin secret">>), command(A, <<"381">>),
            send(A, <<"KILL carol :test">>), command(C, <<"KILL">>),
            {error, closed} = gen_tcp:recv(C, 0, 2000),
            gen_tcp:close(A),
            {ok, D} = connect(Port), {ok, E} = connect(Port),
            register_client(D, <<"dana">>), register_client(E, <<"erin">>),
            send(D, <<"JOIN #disconnect">>), command(D, <<"366">>),
            send(E, <<"JOIN #disconnect">>), command(E, <<"366">>), sync(D),
            gen_tcp:close(D), command(E, <<"QUIT">>),
            send(E, <<"PING alive">>), command(E, <<"PONG">>), gen_tcp:close(E),
            {ok, Bad} = connect(Port), send(Bad, <<"PING :", (binary:copy(<<"x">>, 5000))/binary>>),
            {error, closed} = gen_tcp:recv(Bad, 0, 2000),
            {ok, Flood} = connect(Port),
            lists:foreach(fun(_) -> send(Flood, <<"PONG x">>) end, lists:seq(1, 41)),
            {error, closed} = gen_tcp:recv(Flood, 0, 2000),
            {ok, nil}
        after gen_tcp:close(A), gen_tcp:close(B), gen_tcp:close(C) end
    catch Class:Reason:Stack -> {error, unicode:characters_to_binary(io_lib:format("~p:~p ~p", [Class, Reason, Stack]))}
    after gleam_irc@daemon:stop(Daemon) end.

connect(Port) -> gen_tcp:connect({127,0,0,1}, Port, [binary, {active, false}, {packet, line}], 2000).
send(Socket, Line) -> ok = gen_tcp:send(Socket, [Line, <<"\r\n">>]).
command(Socket, Command) ->
    {ok, Line} = gen_tcp:recv(Socket, 0, 3000),
    {ok, Message = {message, _, _, Actual, _}} = gleam_irc:parse(Line),
    case Actual of Command -> Message; _ -> command(Socket, Command) end.
sync(Socket) -> send(Socket, <<"PING sync">>), command(Socket, <<"PONG">>).
register_client(Socket, Nick) ->
    send(Socket, <<"PASS secret">>), send(Socket, <<"NICK ", Nick/binary>>),
    send(Socket, <<"USER ", Nick/binary, " 0 * :Test user">>), command(Socket, <<"001">>).
