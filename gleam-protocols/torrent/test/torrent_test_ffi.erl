-module(torrent_test_ffi).
-export([loopback/2, line/1, untrusted_tls/1]).
line(S) ->
    inet:setopts(S,[{packet,line},{packet_size,16384}]),
    case gen_tcp:recv(S,0,5000) of {ok,Data} -> {ok,Data}; {error,Why} -> {error,atom_to_binary(Why)} end.
loopback(Server, Client) ->
    Options = [binary, {active, false}, {packet, raw}, {send_timeout, 5000}, {send_timeout_close, true}],
    {ok, L} = gen_tcp:listen(0, [{ip, {127,0,0,1}} | Options]),
    {ok, {_, Port}} = inet:sockname(L),
    Parent = self(), Ref = make_ref(),
    {Pid, Monitor} = spawn_monitor(fun() ->
        Result = try
            {ok, S} = gen_tcp:accept(L, 5000),
            try Server(S) after gen_tcp:close(S) end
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
    after gen_tcp:close(L) end.

untrusted_tls(Client) ->
    {ok, _} = application:ensure_all_started(ssl),
    CertOptions = [{digest, sha256}, {key, {rsa, 2048, 65537}}],
    Config = public_key:pkix_test_data(#{root => CertOptions, peer => CertOptions}),
    {ok, L} = ssl:listen(0, [{ip, {127,0,0,1}}, {active, false} | Config]),
    {ok, {_, Port}} = ssl:sockname(L),
    {Pid, Monitor} = spawn_monitor(fun() ->
        {ok, S} = ssl:transport_accept(L, 5000),
        try
            case ssl:handshake(S, 5000) of
                {error, {tls_alert, {unknown_ca, _}}} -> ok;
                _ -> erlang:error(expected_untrusted_certificate_rejection)
            end
        after ssl:close(S) end
    end),
    try
        Result = Client(Port),
        receive
            {'DOWN', Monitor, process, Pid, normal} -> Result;
            {'DOWN', Monitor, process, Pid, _} -> {error, <<"unexpected TLS server result">>}
        after 6000 -> {error, <<"TLS server timed out">>}
        end
    after
        exit(Pid, kill),
        erlang:demonitor(Monitor, [flush]),
        ssl:close(L)
    end.
