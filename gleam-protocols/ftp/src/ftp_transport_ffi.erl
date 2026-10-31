-module(ftp_transport_ffi).
-export([connect/3, upgrade/2, upgrade/3, send/2, 'receive'/1, receive_timeout/2, close/1, listen/2, accept/1, accept_peer/2, close_listener/1, active_target/3, connect_peer/3, connect_passive/2, active_listener/2, trusted_local/1, encode_ascii/1, decode_ascii/1]).
normal(ok) -> {ok, nil};
normal({error, Why}) -> {error, unicode:characters_to_binary(io_lib:format("~p", [Why]))};
normal(Other) -> Other.
options(Line) ->
    Packet = case Line of true -> line; false -> raw end,
    [binary, {active, false}, {packet, Packet}, {packet_size, 512}, {send_timeout, 5000}, {send_timeout_close, true}].
connect(Host, Port, Line) when Port > 0, Port =< 65535 ->
    case gen_tcp:connect(binary_to_list(Host), Port, options(Line), 5000) of
        {ok, S} -> {ok, {tcp, S}};
        Error -> normal(Error)
    end;
connect(_, _, _) -> {error, <<"invalid port">>}.
upgrade({tcp, S}, Host) ->
    upgrade({tcp, S}, Host, []);
upgrade(_, _) -> {error, <<"already TLS">>}.
upgrade({tcp, S}, Host, Roots) ->
    try
    true = lists:all(fun is_binary/1, Roots),
    application:ensure_all_started(ssl),
    CAs = case Roots of [] -> public_key:cacerts_get(); _ -> Roots end,
    TLS = [{verify, verify_peer}, {cacerts, CAs},
           {server_name_indication, binary_to_list(Host)},
           {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}],
    case ssl:connect(S, TLS, 5000) of
        {ok, TLSocket} -> {ok, {tls, TLSocket}};
        Error -> gen_tcp:close(S), normal(Error)
    end
    catch _:_ -> gen_tcp:close(S), {error, <<"invalid TLS configuration or unavailable trust store">>} end;
upgrade(_, _, _) -> {error, <<"already TLS">>}.
send(_, Data) when not is_binary(Data) -> {error, <<"data must contain whole bytes">>};
send({tcp, S}, Data) -> normal(gen_tcp:send(S, Data));
send({tls, S}, Data) -> normal(ssl:send(S, Data)).
'receive'({tcp, S}) -> normal(gen_tcp:recv(S, 0, 5000));
'receive'({tls, S}) -> normal(ssl:recv(S, 0, 5000)).
receive_timeout({tcp, S}, Timeout) -> normal(gen_tcp:recv(S, 0, Timeout));
receive_timeout({tls, S}, Timeout) -> normal(ssl:recv(S, 0, Timeout)).
close({tcp, S}) -> gen_tcp:close(S), nil;
close({tls, S}) -> ssl:close(S), nil.
listen(Port, Line) ->
    case gen_tcp:listen(Port, [{ip, {127,0,0,1}}, {reuseaddr, true} | options(Line)]) of
        {ok, L} -> {ok, {_, P}} = inet:sockname(L), {ok, {L, P}};
        Error -> normal(Error)
    end.
accept(L) -> case gen_tcp:accept(L, 5000) of {ok, S} -> {ok, {tcp, S}}; Error -> normal(Error) end.
accept_peer(L, Control) ->
    case accept(L) of
        {ok, {tcp, S} = Socket} ->
            case {inet:peername(S), peername(Control)} of
                {{ok, {IP, _}}, {ok, {IP, _}}} -> {ok, Socket};
                _ -> gen_tcp:close(S), {error, <<"data peer differs from control peer">>}
            end;
        Error -> Error
    end.
close_listener(L) -> gen_tcp:close(L), nil.

peername({tcp, S}) -> inet:peername(S);
peername({tls, S}) -> ssl:peername(S).
sockname({tcp, S}) -> inet:sockname(S);
sockname({tls, S}) -> ssl:sockname(S).
trusted_local(S) ->
    case peername(S) of
        {ok, {{127, _, _, _}, _}} -> true;
        {ok, {{0,0,0,0,0,0,0,1}, _}} -> true;
        _ -> false
    end.

active_target(Control, Name, Argument) ->
    try
        {IP, Port} = case Name of
            <<"PORT">> ->
                [A,B,C,D,P,Q] = [binary_to_integer(N) || N <- binary:split(Argument, <<",">>, [global])],
                true = lists:all(fun(N) -> N >= 0 andalso N =< 255 end, [A,B,C,D,P,Q]),
                {{A,B,C,D}, P * 256 + Q};
            <<"EPRT">> ->
                <<Delimiter, _/binary>> = Argument,
                true = Delimiter >= 33 andalso Delimiter =< 126,
                [<<>>, Proto, Host, P, <<>>] = binary:split(Argument, <<Delimiter>>, [global]),
                {ok, Address} = inet:parse_address(binary_to_list(Host)),
                true = (Proto == <<"1">> andalso tuple_size(Address) == 4) orelse
                       (Proto == <<"2">> andalso tuple_size(Address) == 8),
                {Address, binary_to_integer(P)}
        end,
        true = Port >= 1024 andalso Port =< 65535,
        {ok, {IP, _}} = peername(Control),
        {ok, {list_to_binary(inet:ntoa(IP)), Port}}
    catch _:_ -> {error, <<"invalid or foreign active target">>} end.

connect_peer(Control, Host, Port) ->
    case {inet:parse_address(binary_to_list(Host)), peername(Control)} of
        {{ok, IP}, {ok, {IP, _}}} when Port >= 1024, Port =< 65535 -> connect(Host, Port, false);
        _ -> {error, <<"foreign active target">>}
    end.
connect_passive(Control, Port) ->
    case peername(Control) of
        {ok, {IP, _}} -> connect(list_to_binary(inet:ntoa(IP)), Port, false);
        Error -> normal(Error)
    end.
active_listener(Control, Extended) ->
    case sockname(Control) of
        {ok, {IP, _}} ->
            Family = case tuple_size(IP) of 4 -> inet; 8 -> inet6 end,
            case gen_tcp:listen(0, [Family, {ip, IP} | options(false)]) of
                {ok, L} ->
                    {ok, {_, Port}} = inet:sockname(L),
                    Text = case {Extended, IP} of
                        {false, {A,B,C,D}} ->
                            lists:join(",", [integer_to_list(N) || N <- [A,B,C,D,Port div 256,Port rem 256]]);
                        _ ->
                            Proto = case Family of inet -> "1"; inet6 -> "2" end,
                            ["|", Proto, "|", inet:ntoa(IP), "|", integer_to_list(Port), "|"]
                    end,
                    {ok, {L, iolist_to_binary(Text)}};
                Error -> normal(Error)
            end;
        Error -> normal(Error)
    end.

encode_ascii(Bytes) -> iolist_to_binary(encode(Bytes)).
encode(<<>>) -> [];
encode(<<13,10,Rest/binary>>) -> [<<13,10>> | encode(Rest)];
encode(<<10,Rest/binary>>) -> [<<13,10>> | encode(Rest)];
encode(<<13,Rest/binary>>) -> [<<13,0>> | encode(Rest)];
encode(<<Byte,Rest/binary>>) -> [Byte | encode(Rest)].
decode_ascii(Bytes) -> iolist_to_binary(decode(Bytes)).
decode(<<>>) -> [];
decode(<<13,10,Rest/binary>>) -> [10 | decode(Rest)];
decode(<<13,0,Rest/binary>>) -> [13 | decode(Rest)];
decode(<<Byte,Rest/binary>>) -> [Byte | decode(Rest)].
