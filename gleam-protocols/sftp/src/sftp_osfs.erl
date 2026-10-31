-module(sftp_osfs).
-include_lib("kernel/include/file.hrl").
-export([new/1, handle/2, close_all/1]).

new(Root) when is_binary(Root) ->
    try
        true = filename:pathtype(Root) =:= absolute,
        true = byte_size(Root) =< 4096,
        true = binary:match(Root, <<0>>) =:= nomatch,
        Abs = filename:absname(Root),
        false = lists:any(fun(P) -> P =:= <<".">> orelse P =:= <<"..">> end, filename:split(Abs)),
        check_components(filename:split(Abs), <<>>, false),
        {ok, #file_info{type = directory}} = file:read_link_info(Abs),
        {ok, #{root => Abs, handles => #{}, next => 1}}
    catch _:_ -> {error, <<"root must be an existing absolute symlink-free directory">>} end.

close_all(#{handles := Handles}) ->
    maps:foreach(fun(_, H) ->
        case H of {file, Fd, _, _} -> file:close(Fd); _ -> ok end
    end, Handles),
    nil.

handle(#{root := Root} = S, Request) ->
    case global:trans({{sftp_osfs, Root}, self()}, fun() -> guarded_dispatch(S, Request) end, [node()], 3) of
        aborted -> {S, status(ebusy)};
        Reply -> Reply
    end.

guarded_dispatch(S, Request) ->
    try dispatch(S, Request)
    catch
        throw:{fs, Reason} -> {S, status(Reason)};
        error:{badmatch, {error, Reason}} -> {S, status(Reason)};
        error:{badkey, _} -> {S, status(ebadf)};
        error:{badmatch, false} -> {S, status(einval)}
    end.

status(enoent) -> {status, 2, <<"No such file">>, <<>>};
status(eacces) -> {status, 3, <<"Permission denied">>, <<>>};
status(eperm) -> {status, 3, <<"Permission denied">>, <<>>};
status(eof) -> {status, 1, <<"EOF">>, <<>>};
status(enotsup) -> {status, 8, <<"Unsupported attributes or operation">>, <<>>};
status(_) -> {status, 4, <<"Filesystem operation failed">>, <<>>}.

ok_reply(S) -> {S, {status, 0, <<>>, <<>>}}.
must(ok) -> ok;
must({ok, Value}) -> Value;
must({error, Why}) -> throw({fs, Why}).

path(S, Path, MissingLeaf) ->
    Virtual = case gleam_sftp@server:resolve(Path) of
        {ok, P} -> P;
        _ -> throw({fs, eacces})
    end,
    Root = maps:get(root, S),
    Parts = [P || P <- binary:split(Virtual, <<"/">>, [global]), P =/= <<>>],
    check_components(filename:split(Root) ++ Parts, <<>>, MissingLeaf),
    {Virtual, filename:join([Root | Parts])}.

check_components([], _, _) -> ok;
check_components([Part | Rest], Acc, Missing) ->
    Full = case Acc of <<>> -> Part; _ -> filename:join(Acc, Part) end,
    case file:read_link_info(Full) of
        {ok, #file_info{type = symlink}} -> throw({fs, eacces});
        {ok, #file_info{type = directory}} -> check_components(Rest, Full, Missing);
        {ok, #file_info{type = regular, links = 1}} when Rest =:= [] -> ok;
        {error, enoent} when Rest =:= [], Missing -> ok;
        {error, Why} -> throw({fs, Why});
        _ -> throw({fs, eacces})
    end.

info(Path) -> must(file:read_link_info(Path, [{time, posix}])).
attributes(I) ->
    {attributes, {some, I#file_info.size},
     {some, {I#file_info.uid, I#file_info.gid}},
     {some, I#file_info.mode},
     {some, {max(0, I#file_info.atime), max(0, I#file_info.mtime)}}, []}.

room(S) -> true = map_size(maps:get(handles, S)) < 128.
add_handle(S, Handle) ->
    N = maps:get(next, S),
    Id = <<"h", (integer_to_binary(N))/binary>>,
    Handles = maps:put(Id, Handle, maps:get(handles, S)),
    {S#{handles := Handles, next := N + 1}, {handle, Id}}.

validate_attrs({attributes, Size, Owner, Mode, Times, Ext}) ->
    case gleam_sftp@attrs:encode({attributes, Size, Owner, Mode, Times, Ext}) of
        {ok, _} -> ok;
        _ -> throw({fs, einval})
    end,
    case Ext of [] -> ok; _ -> throw({fs, enotsup}) end,
    case Size of {some, N} when N > 1099511627776 -> throw({fs, einval}); _ -> ok end.

apply_attrs(Path, {attributes, Size, Owner, Mode, Times, _}) ->
    case Size of
        none -> ok;
        {some, N} ->
            Fd = must(file:open(Path, [read, write, binary, raw])),
            try must(file:position(Fd, N)), must(file:truncate(Fd)), must(file:sync(Fd))
            after file:close(Fd) end
    end,
    I0 = #file_info{},
    I1 = case Owner of none -> I0; {some, {U, G}} -> I0#file_info{uid = U, gid = G} end,
    I2 = case Mode of none -> I1; {some, M} -> I1#file_info{mode = M band 8#777} end,
    I3 = case Times of none -> I2; {some, {A, Mtime}} -> I2#file_info{atime = A, mtime = Mtime} end,
    case {Owner, Mode, Times} of
        {none, none, none} -> ok;
        _ -> must(file:write_file_info(Path, I3, [{time, posix}]))
    end.

dispatch(S, {open, P, Flags, Attrs}) ->
    room(S),
    true = Flags > 0 andalso Flags =< 63 andalso (Flags band 3) =/= 0,
    Write = Flags band 2 =/= 0,
    Create = Flags band 8 =/= 0,
    Trunc = Flags band 16 =/= 0,
    Excl = Flags band 32 =/= 0,
    Append = Flags band 4 =/= 0,
    true = (not Trunc orelse Write) andalso (not Append orelse Write)
           andalso (not Excl orelse Create),
    validate_attrs(Attrs),
    {_, Full} = path(S, P, Create),
    Exists = case file:read_link_info(Full) of
        {ok, #file_info{type = regular}} -> true;
        {ok, _} -> throw({fs, eisdir});
        {error, enoent} -> false;
        {error, Why} -> throw({fs, Why})
    end,
    case {Exists, Create, Excl} of
        {true, _, true} -> throw({fs, eexist});
        {false, false, _} -> throw({fs, enoent});
        _ -> ok
    end,
    %% Read+write preserves data. Exclusive creates never replace existing files.
    Modes = [binary, raw] ++ case {Exists, Write} of
        {false, _} -> [write, read, exclusive];
        {true, true} -> [read, write];
        _ -> [read]
    end,
    Fd = must(file:open(Full, Modes)),
    try
        case Trunc of true -> must(file:truncate(Fd)), must(file:sync(Fd)); false -> ok end,
        case Exists of
            false -> must(file:change_mode(Full, (info(Full))#file_info.mode band 8#644)), apply_attrs(Full, Attrs);
            true -> ok
        end,
        add_handle(S, {file, Fd, Full, Flags})
    catch Class:Why2:Stack ->
        file:close(Fd),
        case Exists of false -> file:delete(Full); true -> ok end,
        erlang:raise(Class, Why2, Stack)
    end;
dispatch(S, {close, Id}) ->
    H = maps:get(Id, maps:get(handles, S)),
    case H of {file, Fd, _, _} -> must(file:sync(Fd)), must(file:close(Fd)); _ -> ok end,
    ok_reply(S#{handles := maps:remove(Id, maps:get(handles, S))});
dispatch(S, {read, Id, Offset, Length}) ->
    true = Offset >= 0 andalso Offset =< 1099511627776 andalso Length > 0 andalso Length =< 32768,
    case maps:get(Id, maps:get(handles, S)) of
        {file, Fd, _, Flags} when Flags band 1 =/= 0 ->
            case file:pread(Fd, Offset, Length) of
                {ok, Data} -> {S, {data, Data}};
                eof -> {S, status(eof)};
                {error, Why} -> throw({fs, Why})
            end;
        _ -> throw({fs, ebadf})
    end;
dispatch(S, {write, Id, Offset, Data}) ->
    true = is_binary(Data) andalso Offset >= 0 andalso Offset + byte_size(Data) =< 1099511627776 andalso byte_size(Data) =< 32768,
    case maps:get(Id, maps:get(handles, S)) of
        {file, Fd, _, Flags} when Flags band 2 =/= 0 ->
            At = case Flags band 4 of 0 -> Offset; _ -> must(file:position(Fd, eof)) end,
            true = At + byte_size(Data) =< 1099511627776,
            must(file:pwrite(Fd, At, Data)),
            must(file:sync(Fd)),
            ok_reply(S);
        _ -> throw({fs, ebadf})
    end;
dispatch(S, {stat, P}) -> stat_path(S, P);
dispatch(S, {lstat, P}) -> stat_path(S, P);
dispatch(S, {fstat, Id}) ->
    case maps:get(Id, maps:get(handles, S)) of
        {file, Fd, _, _} -> {S, {attrs, attributes(must(file:read_file_info(Fd, [{time, posix}])))}};
        _ -> throw({fs, ebadf})
    end;
dispatch(S, {setstat, P, Attrs}) ->
    validate_attrs(Attrs),
    {_, Full} = path(S, P, false),
    apply_attrs(Full, Attrs), ok_reply(S);
dispatch(S, {fsetstat, Id, Attrs}) ->
    validate_attrs(Attrs),
    case maps:get(Id, maps:get(handles, S)) of
        {file, Fd, Full, Flags} when Flags band 2 =/= 0 ->
            {_, Checked} = path(S, relative(S, Full), false),
            Original = must(file:read_file_info(Fd)),
            Current = info(Checked),
            true = Original#file_info.inode =:= Current#file_info.inode
                   andalso Original#file_info.major_device =:= Current#file_info.major_device,
            apply_attrs(Checked, Attrs), ok_reply(S);
        _ -> throw({fs, ebadf})
    end;
dispatch(S, {open_dir, P}) ->
    room(S),
    {_, Full} = path(S, P, false),
    Names = must(file:list_dir(Full)),
    true = length(Names) =< 10000,
    add_handle(S, {directory, Full, lists:sort(Names)});
dispatch(S, {read_dir, Id}) ->
    case maps:get(Id, maps:get(handles, S)) of
        {directory, _, []} -> {S, status(eof)};
        {directory, Full, Pending} ->
            {Batch, Rest} = lists:split(min(64, length(Pending)), Pending),
            Entries = lists:map(fun(Name) ->
                NameBin = unicode:characters_to_binary(Name),
                {_, Child} = path(S, relative(S, filename:join(Full, NameBin)), false),
                {name, NameBin, <<>>, attributes(info(Child))}
            end, Batch),
            H = maps:put(Id, {directory, Full, Rest}, maps:get(handles, S)),
            {S#{handles := H}, {names, Entries}};
        _ -> throw({fs, ebadf})
    end;
dispatch(S, {mkdir, P, Attrs}) ->
    validate_attrs(Attrs),
    case Attrs of {attributes, none, _, _, _, _} -> ok; _ -> throw({fs, einval}) end,
    {_, Full} = path(S, P, true),
    must(file:make_dir(Full)),
    try
        must(file:change_mode(Full, (info(Full))#file_info.mode band 8#755)),
        apply_attrs(Full, Attrs), ok_reply(S)
    catch Class:Why:Stack -> file:del_dir(Full), erlang:raise(Class, Why, Stack) end;
dispatch(S, {remove, P}) ->
    {V, Full} = path(S, P, false),
    true = V =/= <<"/">>,
    true = (info(Full))#file_info.type =:= regular,
    closed(S, Full), must(file:delete(Full)), ok_reply(S);
dispatch(S, {rmdir, P}) ->
    {V, Full} = path(S, P, false),
    true = V =/= <<"/">>,
    closed(S, Full), must(file:del_dir(Full)), ok_reply(S);
dispatch(S, {rename, From, To}) ->
    {VF, F} = path(S, From, false),
    {VT, T} = path(S, To, true),
    true = VF =/= <<"/">> andalso VT =/= <<"/">>,
    true = not prefix(F, T),
    closed(S, F),
    case file:read_link_info(T) of {error, enoent} -> ok; _ -> throw({fs, eexist}) end,
    must(file:rename(F, T)), ok_reply(S);
dispatch(S, {realpath, P}) ->
    {V, _} = path(S, P, false),
    {S, {names, [{name, V, <<>>, {attributes, none, none, none, none, []}}]}};
dispatch(S, _) -> {S, status(enotsup)}.

stat_path(S, P) ->
    {_, Full} = path(S, P, false),
    {S, {attrs, attributes(info(Full))}}.

relative(#{root := <<"/">>}, Full) -> Full;
relative(#{root := Root}, Full) ->
    N = byte_size(Root),
    <<_:N/binary, Rest/binary>> = Full,
    Rest.

prefix(Parent, Child) ->
    P = <<Parent/binary, "/">>,
    byte_size(Child) >= byte_size(P) andalso binary:part(Child, 0, byte_size(P)) =:= P.

closed(S, Path) ->
    maps:foreach(fun(_, H) ->
        P = case H of {file, _, Name, _} -> Name; {directory, Name, _} -> Name end,
        case P =:= Path orelse prefix(Path, P) of true -> throw({fs, ebusy}); false -> ok end
    end, maps:get(handles, S)).
