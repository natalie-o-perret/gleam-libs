-module(sftp_ssh_keys).
-behaviour(ssh_server_key_api).
-export([host_key/2, is_auth_key/3]).

host_key(Algorithm, Options) -> ssh_file:host_key(Algorithm, Options).

is_auth_key(Key, User, Options) ->
    Private = proplists:get_value(key_cb_private, Options, []),
    Allowed = proplists:get_value(user, Private),
    try
        true = unicode:characters_to_binary(User) =:= Allowed,
        Directory = proplists:get_value(user_dir, Options),
        File = filename:join(Directory, "authorized_keys"),
        {ok, Fd} = file:open(File, [read, binary, raw]),
        Bytes = try
            {ok, Data} = file:pread(Fd, 0, 1048577),
            true = byte_size(Data) =< 1048576,
            Data
        after file:close(Fd) end,
        Entries = ssh_file:decode(Bytes, auth_keys),
        lists:any(fun({Candidate, Attributes}) ->
            Candidate =:= Key andalso proplists:get_value(options, Attributes, []) =:= []
        end, Entries)
    catch _:_ -> false end.
