-module(irc_config_ffi).
-export([environment/1, read_file/1, fail/1]).

environment(Name) ->
    try
        case os:getenv(binary_to_list(Name)) of
            false -> {error, <<"required environment variable is missing">>};
            Value ->
                Bin = unicode:characters_to_binary(Value),
                case is_binary(Bin) andalso byte_size(Bin) > 0 andalso byte_size(Bin) =< 4096 of
                    true -> {ok, Bin}; false -> {error, <<"invalid environment value">>}
                end
        end
    catch _:_ -> {error, <<"invalid environment variable">>} end.

read_file(Path) ->
    case file:open(Path, [read, binary, raw]) of
        {ok, File} ->
            Result = file:read(File, 65537), file:close(File),
            case Result of
                {ok, Text} when byte_size(Text) =< 65536 ->
                    case unicode:characters_to_binary(Text) of
                        Text -> {ok, Text}; _ -> {error, <<"config must be UTF-8">>}
                    end;
                _ -> {error, <<"config is empty or exceeds 64 KiB">>}
            end;
        _ -> {error, <<"cannot read config">>}
    end.

fail(Message) -> io:format(standard_error, "~ts~n", [Message]), erlang:halt(1).
