-module(ftp_filesystem_ffi).
-include_lib("kernel/include/file.hrl").
-export([root/1, read/2, write/3, append/3, stat/2, list/2, mkdir/2, remove/3, rename/3]).

normal(ok) -> {ok, nil};
normal({error, Why}) -> {error, atom_to_binary(Why)};
normal(Other) -> Other.

root(Root) ->
    Abs = filename:absname(Root),
    case checked(Abs, false) of
        {ok, #file_info{type = directory}} -> {ok, Abs};
        _ -> {error, <<"root must be an existing symlink-free directory">>}
    end.

% No descriptor-relative open exists in OTP. The root and every ancestor must
% remain under trusted local ownership. FTP operations cannot create symlinks.
checked(Path, Missing) -> check_parts(filename:split(Path), <<>>, Missing).
check_parts([], Path, _) -> file:read_link_info(Path, [{time, universal}]);
check_parts([Part | Rest], Prefix, Missing) ->
    Path = case Prefix of <<>> -> Part; _ -> filename:join(Prefix, Part) end,
    case file:read_link_info(Path, [{time, universal}]) of
        {ok, #file_info{type = symlink}} -> {error, eperm};
        {ok, #file_info{type = regular, links = N}} when N > 1 -> {error, eperm};
        {ok, #file_info{type = Type}} when Type /= regular, Type /= directory -> {error, eperm};
        {ok, Info} when Rest == [] -> {ok, Info};
        {ok, #file_info{type = directory}} -> check_parts(Rest, Path, Missing);
        {error, enoent} when Missing, Rest == [] -> {ok, missing};
        {error, Why} -> {error, Why};
        _ -> {error, enotdir}
    end.

full(Root, <<"/", Relative/binary>>) -> filename:join(Root, Relative).
run(Root, Fun) ->
    normal(global:trans({{?MODULE, Root}, self()}, Fun)).
with_path(Root, Path, Missing, Fun) ->
    Full = case Path of <<"/">> -> Root; _ -> full(Root, Path) end,
    case checked(Full, Missing) of
        {ok, Info} -> Fun(Full, Info);
        Error -> Error
    end.

read(Root, Path) -> run(Root, fun() -> with_path(Root, Path, false,
    fun(P, #file_info{type = regular, size = Size}) when Size =< 16777216 -> file:read_file(P);
       (_, _) -> {error, eperm} end) end).

write(_, _, Data) when not is_binary(Data) -> {error, <<"data must contain whole bytes">>};
write(Root, Path, Data) when byte_size(Data) =< 16777216 ->
    run(Root, fun() -> write_locked(Root, Path, Data) end);
write(_, _, _) -> {error, <<"file exceeds limit">>}.

write_locked(Root, Path, Data) -> with_path(Root, Path, true,
    fun(P, Info) when Info == missing; Info#file_info.type == regular ->
        Temp = <<P/binary, ".ftp-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
        case file:open(Temp, [write, binary, exclusive, raw]) of
            {ok, F} ->
                Result = try
                    ok = file:change_mode(Temp, 8#600),
                    ok = file:write(F, Data),
                    ok = file:sync(F),
                    ok = file:close(F),
                    file:rename(Temp, P)
                catch error:{badmatch, {error, Why}} -> {error, Why}
                after file:close(F), file:delete(Temp) end,
                Result;
            Error -> Error
        end;
       (_, _) -> {error, eisdir} end).

append(_, _, Data) when not is_binary(Data) -> {error, <<"data must contain whole bytes">>};
append(Root, Path, Data) -> run(Root, fun() ->
    with_path(Root, Path, true, fun(P, Info) ->
        Previous = case Info of
            missing -> {ok, <<>>};
            #file_info{type = regular, size = N} when N + byte_size(Data) =< 16777216 -> file:read_file(P);
            _ -> {error, eperm}
        end,
        case Previous of
            {ok, Bytes} when byte_size(Bytes) + byte_size(Data) =< 16777216 -> write_locked(Root, Path, <<Bytes/binary, Data/binary>>);
            {ok, _} -> {error, efbig};
            Error -> Error
        end
    end)
end).

metadata(Name, #file_info{type = Type, size = Size, mtime = {{Y,M,D},{H,I,S}}}) ->
    Time = iolist_to_binary(io_lib:format("~4..0B~2..0B~2..0B~2..0B~2..0B~2..0B", [Y,M,D,H,I,S])),
    {metadata, Name, Type == directory, Size, Time}.
stat(Root, Path) -> run(Root, fun() -> with_path(Root, Path, false,
    fun(P, Info) -> {ok, metadata(filename:basename(P), Info)} end) end).
list(Root, Path) -> run(Root, fun() -> with_path(Root, Path, false,
    fun(P, #file_info{type = directory}) ->
        case file:list_dir(P) of
            {ok, Names} when length(Names) =< 1000 -> list_entries(P, lists:sort(Names), []);
            {ok, _} -> {error, emfile};
            Error -> Error
        end;
       (_, _) -> {error, enotdir} end) end).
list_entries(_, [], Acc) -> {ok, lists:reverse(Acc)};
list_entries(P, [Name | Rest], Acc) ->
    B = unicode:characters_to_binary(Name),
    Safe = binary:match(B, [<<13>>, <<10>>, <<0>>, <<"\\">>]) == nomatch,
    case {Safe, checked(filename:join(P, B), false)} of
        {true, {ok, Info}} -> list_entries(P, Rest, [metadata(B, Info) | Acc]);
        _ -> list_entries(P, Rest, Acc)
    end.
mkdir(Root, Path) -> run(Root, fun() -> with_path(Root, Path, true,
    fun(P, missing) -> case file:make_dir(P) of ok -> file:change_mode(P, 8#700); Error -> Error end;
       (_, _) -> {error, eexist} end) end).
remove(_, <<"/">>, _) -> {error, <<"cannot remove root">>};
remove(Root, Path, Directory) -> run(Root, fun() -> with_path(Root, Path, false,
    fun(P, #file_info{type = directory}) when Directory -> file:del_dir(P);
       (P, #file_info{type = regular}) when not Directory -> file:delete(P);
       (_, _) -> {error, eperm} end) end).
rename(_, <<"/">>, _) -> {error, <<"cannot rename root">>};
rename(_, _, <<"/">>) -> {error, <<"cannot replace root">>};
rename(Root, From, To) -> run(Root, fun() -> with_path(Root, From, false,
    fun(Source, _) -> with_path(Root, To, true,
        fun(Target, missing) -> file:rename(Source, Target);
           (_, _) -> {error, eexist} end) end) end).
