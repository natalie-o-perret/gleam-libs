-module(irc_daemon_ffi).
-export([start/2, stop/1, wait/1]).

start(State, Port) when Port >= 0, Port =< 65535 ->
    Parent = self(), Ref = make_ref(),
    {Pid, Monitor} = spawn_monitor(fun() -> init(Parent, Ref, State, Port) end),
    receive
        {Ref, {ok, Bound}} -> demonitor(Monitor, [flush]), {ok, {Pid, Bound}};
        {Ref, {error, Why}} -> demonitor(Monitor, [flush]), {error, Why};
        {'DOWN', Monitor, process, Pid, _} -> {error, <<"listener failed">>}
    after 5000 -> exit(Pid, kill), {error, <<"listener start timeout">>}
    end;
start(_, _) -> {error, <<"invalid port">>}.

init(Parent, Ref, State, Port) ->
    Options = [binary, {ip, {127,0,0,1}}, {active, false}, {packet, line},
        {packet_size, 4608}, {reuseaddr, true}, {backlog, 64},
        {send_timeout, 100}, {send_timeout_close, true}],
    case gen_tcp:listen(Port, Options) of
        {ok, Listener} ->
            {ok, {_, Bound}} = inet:sockname(Listener), Owner = self(),
            {Acceptor, Monitor} = spawn_monitor(fun() -> accept(Listener, Owner) end),
            Parent ! {Ref, {ok, Bound}}, erlang:send_after(1000, self(), tick),
            loop(State, Listener, Acceptor, Monitor, #{}, 1);
        {error, _} -> Parent ! {Ref, {error, <<"cannot bind loopback listener">>}}
    end.

accept(Listener, Owner) ->
    case gen_tcp:accept(Listener) of
        {ok, Socket} ->
            case gen_tcp:controlling_process(Socket, Owner) of
                ok -> Owner ! {accepted, self(), Socket},
                    receive accepted -> accept(Listener, Owner) after 5000 -> gen_tcp:close(Socket) end;
                _ -> gen_tcp:close(Socket)
            end;
        _ -> ok
    end.

% shortcut: sends share dispatch, split writers before accepting untrusted peers.
loop(State, Listener, Acceptor, Monitor, Clients, Next) ->
    receive
        {accepted, Acceptor, Socket} ->
            Acceptor ! accepted,
            case map_size(Clients) < 256 of
                false -> gen_tcp:close(Socket), loop(State, Listener, Acceptor, Monitor, Clients, Next);
                true ->
                    Now = erlang:monotonic_time(second),
                    % Only the loopback listener makes this trusted-local assertion.
                    New = gleam_irc@server:attach_secure(State, Next, true),
                    inet:setopts(Socket, [{active, once}]),
                    loop(New, Listener, Acceptor, Monitor,
                        Clients#{Socket => {Next, Now, 0, Now, Now}}, Next + 1)
            end;
        {tcp, Socket, Line} ->
            case maps:find(Socket, Clients) of
                error -> loop(State, Listener, Acceptor, Monitor, Clients, Next);
                {ok, {Id, Window, Count, Born, _}} ->
                    Now = erlang:monotonic_time(second),
                    {Start, Rate} = case Now - Window >= 2 of true -> {Now, 1}; false -> {Window, Count + 1} end,
                    Parsed = case Rate =< 40 andalso unicode:characters_to_binary(Line) =:= Line of
                        true -> gleam_irc:parse(Line);
                        false -> {error, nil}
                    end,
                    case Parsed of
                        {ok, Message} ->
                            case gleam_irc@server:handle(State, Id, Message) of
                                {ok, {NewState, Deliveries}} ->
                                    C0 = Clients#{Socket => {Id, Start, Rate, Born, Now}},
                                    {S1, C1} = deliver(NewState, C0, Deliveries),
                                    C2 = maps:filter(fun(PeerSocket, {Peer, _, _, _, _}) ->
                                        case gleam_irc@server:connected(S1, Peer) of
                                            false -> gen_tcp:close(PeerSocket), false;
                                            true -> true
                                        end
                                    end, C1),
                                    case maps:is_key(Socket, C2) of true -> inet:setopts(Socket, [{active, once}]); false -> ok end,
                                    S2 = S1,
                                    loop(S2, Listener, Acceptor, Monitor, C2, Next);
                                _ ->
                                    {S, C} = drop(State, Clients, Socket, <<"Invalid message">>),
                                    loop(S, Listener, Acceptor, Monitor, C, Next)
                            end;
                        _ ->
                            {S, C} = drop(State, Clients, Socket, <<"Input or rate limit exceeded">>),
                            loop(S, Listener, Acceptor, Monitor, C, Next)
                    end
            end;
        {tcp_closed, Socket} ->
            {S, C} = drop(State, Clients, Socket, <<"Connection closed">>),
            loop(S, Listener, Acceptor, Monitor, C, Next);
        {tcp_error, Socket, _} ->
            {S, C} = drop(State, Clients, Socket, <<"Socket error">>),
            loop(S, Listener, Acceptor, Monitor, C, Next);
        tick ->
            Now = erlang:monotonic_time(second),
            Expired = [Socket || {Socket, {Id, _, _, Born, Last}} <- maps:to_list(Clients),
                Now - Last > 120 orelse (Now - Born > 30 andalso not gleam_irc@server:is_registered(State, Id))],
            {S, C} = lists:foldl(fun(Socket, {S0, C0}) -> drop(S0, C0, Socket, <<"Connection timeout">>) end,
                {State, Clients}, Expired),
            erlang:send_after(1000, self(), tick), loop(S, Listener, Acceptor, Monitor, C, Next);
        {stop, From, Ref} ->
            gen_tcp:close(Listener), maps:foreach(fun(Socket, _) -> gen_tcp:close(Socket) end, Clients),
            exit(Acceptor, shutdown), From ! {Ref, stopped};
        {'DOWN', Monitor, process, Acceptor, _} ->
            gen_tcp:close(Listener), maps:foreach(fun(Socket, _) -> gen_tcp:close(Socket) end, Clients)
    end.

deliver(State, Clients, Deliveries) ->
    lists:foldl(fun({delivery, Id, Message}, {S, C}) ->
        case [Socket || {Socket, {Peer, _, _, _, _}} <- maps:to_list(C), Peer =:= Id] of
            [] -> {S, C};
            [Socket] ->
                case gleam_irc:format(Message) of
                    {ok, Wire} -> case gen_tcp:send(Socket, Wire) of
                        ok -> {S, C}; _ -> drop(S, C, Socket, <<"Write failed">>) end;
                    _ -> drop(S, C, Socket, <<"Output exceeds IRC limits">>)
                end
        end
    end, {State, Clients}, Deliveries).

drop(State, Clients, Socket, Reason) ->
    gen_tcp:close(Socket),
    case maps:take(Socket, Clients) of
        error -> {State, Clients};
        {{Id, _, _, _, _}, Rest} ->
            {NewState, Deliveries} = gleam_irc@server:disconnect(State, Id, Reason),
            deliver(NewState, Rest, Deliveries)
    end.

stop(Pid) ->
    Ref = make_ref(), Monitor = monitor(process, Pid), Pid ! {stop, self(), Ref},
    receive {Ref, stopped} -> demonitor(Monitor, [flush]); {'DOWN', Monitor, process, Pid, _} -> ok
    after 5000 -> demonitor(Monitor, [flush]), exit(Pid, shutdown) end, nil.
wait(Pid) -> Ref = monitor(process, Pid), receive {'DOWN', Ref, process, Pid, _} -> nil end.
