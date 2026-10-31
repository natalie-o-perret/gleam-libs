-module(irc_interactive_ffi).
-export([interactive/1]).

interactive(Socket) ->
    Owner = self(), {Reader, Monitor} = spawn_monitor(fun() -> read(Owner) end),
    try active(Socket), loop(Socket, Reader, Monitor)
    catch _:_ -> {error, <<"interactive connection failed">>}
    after exit(Reader, shutdown) end.

read(Owner) ->
    case io:get_line("") of
        eof -> Owner ! input_eof;
        {error, _} -> Owner ! input_eof;
        Line -> Owner ! {input, unicode:characters_to_binary(Line)},
            receive input_ack -> read(Owner) end
    end.

active({tcp, S}) -> ok = inet:setopts(S, [{active, once}]);
active({tls, S}) -> ok = ssl:setopts(S, [{active, once}]).

loop(Socket = {_, S}, Reader, Monitor) ->
    receive
        {input, Line} ->
            case gleam_irc:parse(Line) of
                {ok, Message} ->
                    {ok, Wire} = gleam_irc:format(Message),
                    case irc_transport_ffi:send(Socket, Wire) of
                        {ok, nil} -> Reader ! input_ack, loop(Socket, Reader, Monitor);
                        Error -> Error
                    end;
                _ -> io:format("Invalid IRC line~n"), Reader ! input_ack, loop(Socket, Reader, Monitor)
            end;
        {Kind, S, Line} when Kind =:= tcp; Kind =:= ssl ->
            case gleam_irc:parse(Line) of
                {ok, {message, _, _, <<"PING">>, Params}} ->
                    {ok, Wire} = gleam_irc:format({message, [], none, <<"PONG">>, Params}),
                    {ok, nil} = irc_transport_ffi:send(Socket, Wire);
                {ok, _} ->
                    % Do not let a remote peer inject terminal control sequences.
                    Chars = unicode:characters_to_list(Line),
                    Safe = [C || C <- Chars, C =:= 10 orelse (C >= 32 andalso C =/= 127 andalso not (C >= 128 andalso C =< 159))],
                    io:format("~ts", [Safe]);
                _ -> error(invalid_line)
            end,
            active(Socket), loop(Socket, Reader, Monitor);
        {Kind, S} when Kind =:= tcp_closed; Kind =:= ssl_closed -> {ok, nil};
        {Kind, S, _} when Kind =:= tcp_error; Kind =:= ssl_error -> {error, <<"connection failed">>};
        input_eof -> {ok, nil};
        {'DOWN', Monitor, process, Reader, _} -> {ok, nil}
    end.
