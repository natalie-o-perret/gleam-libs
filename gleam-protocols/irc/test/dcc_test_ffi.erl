-module(dcc_test_ffi).
-export([loopback/2]).
loopback(Server, Client) ->
    {ok, {L, Port}} = irc_transport_ffi:listen_data(),
    Parent = self(), Ref = make_ref(),
    {Pid, Monitor} = spawn_monitor(fun() ->
        Result = try
            {ok, S} = irc_transport_ffi:accept(L),
            try Server(S) after irc_transport_ffi:close(S) end
        catch C:R -> {error, unicode:characters_to_binary(io_lib:format("~p:~p", [C,R]))} end,
        Parent ! {Ref, Result}
    end),
    try
        {ok, C} = irc_transport_ffi:connect_data(2130706433, Port),
        ClientResult = try Client(C) after irc_transport_ffi:close(C) end,
        receive
            {Ref, {ok, _}} -> erlang:demonitor(Monitor, [flush]), ClientResult;
            {Ref, Error} -> erlang:demonitor(Monitor, [flush]), Error;
            {'DOWN', Monitor, process, Pid, Why} -> {error, unicode:characters_to_binary(io_lib:format("~p",[Why]))}
        after 6000 -> exit(Pid, kill), {error, <<"server timed out">>}
        end
    after irc_transport_ffi:close_listener(L) end.
