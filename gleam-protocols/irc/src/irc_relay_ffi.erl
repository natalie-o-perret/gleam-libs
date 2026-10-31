-module(irc_relay_ffi).
-export([relay/2]).

relay(Up, Down) ->
    try
        active(Up), active(Down), loop(Up, Down, #{})
    catch _:_ -> {error, <<"relay socket failed">>}
    after irc_transport_ffi:close(Up), irc_transport_ffi:close(Down) end.

active({tcp, S}) -> ok = inet:setopts(S, [{active, once}]);
active({tls, S}) -> ok = ssl:setopts(S, [{active, once}]).

loop(Up = {_, US}, Down = {_, DS}, Rates) ->
    receive
        {Kind, Socket, Line} when (Kind =:= tcp orelse Kind =:= ssl), (Socket =:= US orelse Socket =:= DS) ->
            Now = erlang:monotonic_time(second),
            {Start, Count} = maps:get(Socket, Rates, {Now, 0}),
            {Window, N} = case Now - Start >= 2 of true -> {Now, 1}; false -> {Start, Count + 1} end,
            case N =< 40 andalso unicode:characters_to_binary(Line) =:= Line of
                false -> {error, <<"relay input or rate limit exceeded">>};
                true ->
                    {ok, Message = {message, _, _, Command, Params}} = gleam_irc:parse(Line),
                    Source = case Socket of US -> Up; DS -> Down end,
                    Target = case Socket of US -> Down; DS -> Up end,
                    Result = case Command of
                        <<"PING">> -> send(Source, {message, [], none, <<"PONG">>, Params});
                        <<"PONG">> -> {ok, nil};
                        _ when Socket =:= US -> send(Target, Message);
                        _ -> case gleam_irc@bouncer:filter(Message) of
                            {ok, Safe} -> send(Target, Safe);
                            Rejected -> Rejected
                        end
                    end,
                    case Result of
                        {ok, nil} when Command =:= <<"QUIT">> -> {ok, nil};
                        {ok, nil} -> active(Source), loop(Up, Down, Rates#{Socket => {Window, N}});
                        Error -> Error
                    end
            end;
        {Kind, Socket} when (Kind =:= tcp_closed orelse Kind =:= ssl_closed), (Socket =:= US orelse Socket =:= DS) -> {ok, nil};
        {Kind, Socket, _} when (Kind =:= tcp_error orelse Kind =:= ssl_error), (Socket =:= US orelse Socket =:= DS) -> {error, <<"relay connection failed">>}
    after 120000 -> {error, <<"relay idle timeout">>}
    end.

send(Socket, Message) ->
    case gleam_irc:format(Message) of
        {ok, Wire} -> irc_transport_ffi:send(Socket, Wire);
        Error -> Error
    end.
