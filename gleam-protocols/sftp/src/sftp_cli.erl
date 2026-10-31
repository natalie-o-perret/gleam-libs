-module(sftp_cli).
-export([main/0]).

main() ->
    case init:get_plain_arguments() of
        [Root, HostKeys, AuthKeys, User, Bind, Port] ->
            Result = try
                sftp_ssh:listen({server_config, list_to_binary(Bind), list_to_integer(Port),
                    list_to_binary(Root), list_to_binary(HostKeys), list_to_binary(AuthKeys),
                    list_to_binary(User), 30000})
            catch _:_ -> {error, <<"invalid arguments">>} end,
            case Result of
                {ok, Listener} ->
                    io:format("SFTP listener started~n"),
                    receive stop -> sftp_ssh:stop(Listener), nil end;
                {error, Why} -> io:format(standard_error, "~s~n", [Why]), erlang:halt(1)
            end;
        _ ->
            io:format(standard_error,
                "usage: gleam run -m gleam_sftp/cli -- ROOT HOST_KEYS AUTH_KEYS USER BIND PORT~n", []),
            erlang:halt(2)
    end.
