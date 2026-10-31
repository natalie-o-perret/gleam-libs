-module(gleam_sql_ffi).
-export([open/1, close/1, interrupt/1, scope_connection/2, execute/3,
         with_cursor/4, next/1, with_transaction/2]).

open(Path) ->
    case esqlite3:open(binary_to_list(Path)) of
        {ok, Raw} ->
            Ref = make_ref(),
            put({?MODULE, Ref}, idle),
            {ok, {connection, self(), Ref, Raw, none}};
        {error, Reason} -> db_error(<<"open">>, Reason)
    end.

validate({connection, Owner, Ref, Raw, Scope}) ->
    case Owner =:= self() of
        false -> {error, wrong_owner};
        true ->
            case {get({?MODULE, Ref}), Scope} of
                {undefined, _} -> {error, closed};
                {idle, none} -> {ok, Raw};
                {{transaction, Token}, Token} -> {ok, Raw};
                _ -> {error, invalid_transaction}
            end
    end.

close(C = {connection, _, Ref, _, Scope}) ->
    case validate(C) of
        {ok, Raw} when Scope =:= none ->
            case get({?MODULE, Ref}) of
                idle ->
                    case esqlite3:close(Raw) of
                        ok -> erase({?MODULE, Ref}), {ok, nil};
                        {error, Reason} -> db_error(<<"close">>, Reason)
                    end;
                _ -> {error, invalid_transaction}
            end;
        {ok, _} -> {error, invalid_transaction};
        Error -> Error
    end.

interrupt({connection, _, _, Raw, none}) ->
    try esqlite3:interrupt(Raw) of
        ok -> {ok, nil};
        {error, Reason} -> db_error(<<"interrupt">>, Reason)
    catch error:closed -> {error, closed}
    end;
interrupt({connection, _, _, _, _}) -> {error, invalid_transaction}.

scope_connection(Connection, Run) ->
    try Run() of
        Result -> combine(Result, close(Connection))
    catch Class:Reason:Stack ->
        close(Connection),
        erlang:raise(Class, Reason, Stack)
    end.

with_cursor(Connection, Sql, Args, Run) ->
    case validate(Connection) of
        {ok, Raw} ->
            case esqlite3:prepare(Raw, Sql) of
                {ok, Statement} ->
                    Ref = make_ref(),
                    put({?MODULE, cursor, Ref}, active),
                    try
                        case initialise(Statement, Args) of
                            {ok, Names} -> Run({cursor, self(), Ref, Connection,
                                               Statement, Names});
                            Error -> Error
                        end
                    after
                        erase({?MODULE, cursor, Ref}),
                        finalize(Statement)
                    end;
                {error, Reason} -> db_error(<<"prepare">>, Reason)
            end;
        Error -> Error
    end.

initialise(Statement, Args) ->
    try
        Names = esqlite3:column_names(Statement),
        case lists:all(fun valid_value/1, Args) of
            false -> db_error(<<"bind">>, invalid_parameter);
            true ->
                case esqlite3:bind(Statement, [value(A) || A <- Args]) of
                    ok -> {ok, Names};
                    {error, Reason} -> db_error(<<"bind">>, Reason)
                end
        end
    catch error:no_prepared_statement -> db_error(<<"prepare">>, empty_statement)
    end.

valid_value({integer, N}) -> N >= -9223372036854775808 andalso N =< 9223372036854775807;
valid_value({blob, Bytes}) -> is_binary(Bytes);
valid_value(_) -> true.

%% Pinned esqlite 0.10.0 exposes this private-statement finaliser at NIF level.
%% No statement escapes its scope, so it cannot be finalised during another step.
finalize({esqlite3_stmt, Ref}) ->
    esqlite3_nif:finalize_query_statement(Ref).

value({integer, N}) -> N;
value({real, N}) -> N;
value({text, Text}) -> Text;
value({blob, Bytes}) -> {blob, Bytes};
value(null) -> undefined.

next({cursor, Owner, Ref, Connection, Statement, Names}) ->
    case Owner =:= self() of
        false -> {error, wrong_owner};
        true ->
            case get({?MODULE, cursor, Ref}) of
                undefined -> {error, closed};
                done -> {ok, none};
                {failed, Error} -> Error;
                active ->
                    case validate(Connection) of
                        {ok, _} ->
                            case esqlite3:step(Statement) of
                                '$done' ->
                                    put({?MODULE, cursor, Ref}, done),
                                    {ok, none};
                                '$busy' -> fail_cursor(Ref, busy);
                                {error, Reason} -> fail_cursor(Ref, Reason);
                                Row when is_list(Row) ->
                                    {ok, {some, maps:from_list(lists:zip(Names, Row))}}
                            end;
                        Error -> Error
                    end
            end
    end.

fail_cursor(Ref, Reason) ->
    Error = db_error(<<"step">>, Reason),
    put({?MODULE, cursor, Ref}, {failed, Error}),
    Error.

execute(Connection, Sql, Args) ->
    with_cursor(Connection, Sql, Args, fun
      ({cursor, _, _, _, _, [_ | _]}) -> {error, unexpected_rows};
      (Cursor) ->
        case next(Cursor) of
            {ok, none} ->
                {ok, Raw} = validate(Connection),
                {ok, {execution, esqlite3:changes(Raw), esqlite3:last_insert_rowid(Raw)}};
            {ok, {some, _}} -> {error, unexpected_rows};
            Error -> Error
        end
    end).

with_transaction(Connection = {connection, Owner, Ref, _, Scope}, Run) ->
    case validate(Connection) of
        {ok, Raw} when Scope =:= none ->
            case command(Raw, <<"BEGIN">>) of
                {ok, nil} ->
                    Token = make_ref(),
                    put({?MODULE, Ref}, {transaction, Token}),
                    Tx = {connection, Owner, Ref, Raw, Token},
                    try
                        case Run(Tx) of
                            {ok, _} = Success ->
                                case command(Raw, <<"COMMIT">>) of
                                    {ok, nil} -> Success;
                                    Error -> combine(Error, command(Raw, <<"ROLLBACK">>))
                                end;
                            {error, _} = Error ->
                                combine(Error, command(Raw, <<"ROLLBACK">>))
                        end
                    catch Class:Reason:Stack ->
                        command(Raw, <<"ROLLBACK">>),
                        erlang:raise(Class, Reason, Stack)
                    after put({?MODULE, Ref}, idle)
                    end;
                Error -> Error
            end;
        {ok, _} -> {error, invalid_transaction};
        Error -> Error
    end.

command(Raw, Sql) ->
    case esqlite3:exec(Raw, Sql) of
        ok -> {ok, nil};
        {error, Reason} -> db_error(Sql, Reason)
    end.

combine(Result, {ok, nil}) -> Result;
combine({ok, _}, {error, _} = Error) -> Error;
combine({error, Primary}, {error, Cleanup}) -> {error, {cleanup, Primary, Cleanup}}.

db_error(Operation, Reason) ->
    {error, {database, Operation, iolist_to_binary(io_lib:format("~p", [Reason]))}}.
