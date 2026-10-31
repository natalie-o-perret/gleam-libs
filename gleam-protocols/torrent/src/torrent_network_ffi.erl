-module(torrent_network_ffi).
-export([connect/2, read/2, send/2, close/1, http_get/2]).
normal(ok) -> {ok, nil};
normal({error, Why}) -> {error, unicode:characters_to_binary(io_lib:format("~p",[Why]))};
normal(Other) -> Other.
connect(Host, Port) when Port > 0, Port =< 65535 ->
    normal(gen_tcp:connect(binary_to_list(Host), Port,
        [binary, {active,false}, {packet,raw}, {send_timeout,5000}, {send_timeout_close,true}],5000));
connect(_, _) -> {error, <<"invalid port">>}.
read(Socket, Length) when Length > 0, Length =< 1048576 -> normal(gen_tcp:recv(Socket,Length,5000));
read(_, _) -> {error, <<"invalid read length">>}.
send(Socket, Data) -> normal(gen_tcp:send(Socket,Data)).
close(Socket) -> gen_tcp:close(Socket), nil.
http_get(URL, Host) ->
    application:ensure_all_started(inets),
    application:ensure_all_started(ssl),
    TLS = [{verify, verify_peer}, {cacerts, public_key:cacerts_get()},
           {server_name_indication, binary_to_list(Host)},
           {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}],
    Options = [{timeout, 30000}, {connect_timeout, 5000}, {autoredirect, false},
               {autoretry, 0}, {ssl, TLS}],
    case httpc:request(get, {binary_to_list(URL), []}, Options,
                       [{body_format, binary}, {max_body_size, 1048576}, {max_header_size, 16384}]) of
        {ok, {{_, 200, _}, _, Body}} -> {ok, Body};
        {ok, {{_, Code, _}, _, _}} -> {error, iolist_to_binary(io_lib:format("HTTP status ~B",[Code]))};
        Error -> normal(Error)
    end.
