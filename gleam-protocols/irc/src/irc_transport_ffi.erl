-module(irc_transport_ffi).
-export([connect/3, send/2, receive_line/1, close/1, listen/1, accept/1, close_listener/1, connect_data/2, listen_data/0, read_data/2]).
normal(ok) -> {ok, nil};
normal({error, Why}) -> {error, unicode:characters_to_binary(io_lib:format("~p", [Why]))};
normal(Other) -> Other.
options() -> [binary, {active, false}, {packet, line}, {packet_size, 4608}, {send_timeout, 5000}, {send_timeout_close, true}].
connect(Host, Port, false) when Port > 0, Port =< 65535 ->
    case gen_tcp:connect(binary_to_list(Host), Port, options(), 5000) of
        {ok, S} -> {ok, {tcp, S}};
        Error -> normal(Error)
    end;
connect(Host, Port, true) when Port > 0, Port =< 65535 ->
    application:ensure_all_started(ssl),
    TLS = [{verify, verify_peer}, {cacerts, public_key:cacerts_get()},
           {server_name_indication, binary_to_list(Host)},
           {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}],
    case ssl:connect(binary_to_list(Host), Port, options() ++ TLS, 5000) of
        {ok, S} -> {ok, {tls, S}};
        Error -> normal(Error)
    end;
connect(_, _, _) -> {error, <<"invalid port">>}.
send({tcp, S}, Data) when is_binary(Data) -> normal(gen_tcp:send(S, Data));
send({tls, S}, Data) when is_binary(Data) -> normal(ssl:send(S, Data));
send(_, _) -> {error, <<"socket writes require whole bytes">>}.
receive_line({tcp, S}) -> valid(normal(gen_tcp:recv(S, 0, 5000)));
receive_line({tls, S}) -> valid(normal(ssl:recv(S, 0, 5000))).
valid({ok, Data}) -> case unicode:characters_to_binary(Data) of Data -> {ok, Data}; _ -> {error, <<"invalid UTF-8">>} end;
valid(Error) -> Error.
close({tcp, S}) -> gen_tcp:close(S), nil;
close({tls, S}) -> ssl:close(S), nil.
listen(Port) ->
    case gen_tcp:listen(Port, [{ip, {127,0,0,1}}, {reuseaddr, true} | options()]) of
        {ok, L} -> {ok, {_, P}} = inet:sockname(L), {ok, {L, P}};
        Error -> normal(Error)
    end.
accept(L) -> case gen_tcp:accept(L, 5000) of {ok, S} -> {ok, {tcp, S}}; Error -> normal(Error) end.
close_listener(L) -> gen_tcp:close(L), nil.
connect_data(Address, Port) when Address >= 0, Address =< 4294967295, Port > 0, Port =< 65535 ->
    <<A,B,C,D>> = <<Address:32>>,
    case gen_tcp:connect({A,B,C,D}, Port, [binary,{active,false},{packet,raw},{send_timeout,5000},{send_timeout_close,true}],5000) of
        {ok,S} -> {ok,{tcp,S}};
        Error -> normal(Error)
    end;
connect_data(_, _) -> {error, <<"invalid DCC address or port">>}.
listen_data() ->
    case gen_tcp:listen(0,[binary,{active,false},{packet,raw},{ip,{127,0,0,1}},{send_timeout,5000},{send_timeout_close,true}]) of
        {ok,L} -> {ok,{_,P}} = inet:sockname(L), {ok,{L,P}};
        Error -> normal(Error)
    end.
read_data({tcp,S}, Length) when Length > 0, Length =< 16384 -> normal(gen_tcp:recv(S,Length,5000));
read_data(_, _) -> {error, <<"invalid DCC read length">>}.
