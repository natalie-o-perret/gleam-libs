-module(sftp_ssh_subsystem).
-behaviour(ssh_server_channel).
-export([init/1, handle_msg/2, handle_ssh_msg/2, terminate/2, feed/3]).

init([Root, Timeout]) ->
    case gleam_sftp@osfs:backend(Root) of
        {ok, Backend} ->
            Timer = erlang:start_timer(Timeout, self(), idle),
            {ok, #{backend => Backend, buffer => <<>>, ready => false,
                   timeout => Timeout, timer => Timer, channel => undefined}};
        {error, Why} -> {stop, Why}
    end.

handle_msg({ssh_channel_up, Id, CM}, S) -> {ok, S#{channel := Id, cm => CM}};
handle_msg({timeout, Ref, idle}, #{timer := Ref, channel := Id} = S) -> {stop, Id, S};
handle_msg(_, S) -> {ok, S}.

handle_ssh_msg({ssh_cm, CM, {data, Id, 0, Data}}, S) ->
    Send = fun(Bytes) -> ssh_connection:send(CM, Id, Bytes, maps:get(timeout, S)) end,
    case feed(Data, S, Send) of
        {ok, Next} ->
            erlang:cancel_timer(maps:get(timer, S)),
            Timer = erlang:start_timer(maps:get(timeout, S), self(), idle),
            {ok, Next#{timer := Timer}};
        {error, Next} -> {stop, Id, Next}
    end;
handle_ssh_msg({ssh_cm, _, {signal, _, _}}, S) -> {ok, S};
handle_ssh_msg({ssh_cm, _, {eof, Id}}, S) -> {stop, Id, S};
handle_ssh_msg({ssh_cm, _, {closed, Id}}, S) -> {stop, Id, S};
handle_ssh_msg({ssh_cm, _, {exit_status, Id, _}}, S) -> {stop, Id, S};
handle_ssh_msg({ssh_cm, _, {exit_signal, Id, _, _, _}}, S) -> {stop, Id, S};
handle_ssh_msg({ssh_cm, _, {data, Id, _, _}}, S) -> {stop, Id, S}.

terminate(_, S) ->
    erlang:cancel_timer(maps:get(timer, S)),
    {backend, State, _, Release} = maps:get(backend, S),
    Release(State),
    ok.

%% Internal stream driver also exercised without an SSH connection by tests.
feed(Data, #{buffer := Buffer} = S, Send)
  when is_binary(Data), byte_size(Data) =< 262144,
       byte_size(Buffer) + byte_size(Data) =< 16777220 ->
    frames(S#{buffer := <<Buffer/binary, Data/binary>>}, Send);
feed(_, S, _) -> {error, S}.

frames(#{buffer := Buffer} = S, _) when byte_size(Buffer) < 4 -> {ok, S};
frames(#{buffer := <<Length:32, _/binary>>} = S, _)
  when Length =:= 0; Length > 16777216 -> {error, S};
frames(#{buffer := <<Length:32, Rest/binary>>} = S, _) when byte_size(Rest) < Length -> {ok, S};
frames(#{buffer := <<Length:32, Rest/binary>>, ready := Ready, backend := B} = S, Send) ->
    <<Kind, Payload:(Length-1)/binary, Tail/binary>> = Rest,
    Result = case Ready of
        false when Kind =:= 1, Payload =:= <<3:32>> -> {ok, {B, {packet, 2, <<3:32>>}}};
        false -> {error, handshake};
        true -> gleam_sftp@backend:dispatch(B, {packet, Kind, Payload})
    end,
    case Result of
        {ok, {NextBackend, Reply}} ->
            Next = S#{backend := NextBackend, buffer := Tail, ready := true},
            case gleam_sftp:encode(Reply) of
                {ok, Bytes} -> case Send(Bytes) of ok -> frames(Next, Send); _ -> {error, Next} end;
                _ -> {error, Next}
            end;
        {error, {NextBackend, _}} -> {error, S#{backend := NextBackend}};
        _ -> {error, S}
    end.
