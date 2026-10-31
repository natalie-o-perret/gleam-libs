-module(gleam_sql_test_ffi).
-export([catch_exception/1, raise_exception/0, with_interrupter/2, other_process/1,
         scope_connection_exception/1, interrupter_owner_death/1,
         require_cancellation_schedulers/0]).

require_cancellation_schedulers() ->
    case erlang:system_info(dirty_io_schedulers) of
        Count when Count >= 2 -> nil;
        Count -> erlang:error({insufficient_dirty_io_schedulers, Count,
            <<"Cancellation test requires at least 2 dirty I/O schedulers. Set ERL_FLAGS='+SDio 2'.">>})
    end.

catch_exception(Run) ->
    try Run(), false
    catch error:test_exception -> true
    end.

raise_exception() -> erlang:error(test_exception).

scope_connection_exception(Connection) ->
    gleam_sql_ffi:scope_connection(Connection, fun raise_exception/0).

with_interrupter(Connection, Run) ->
    {Pid, Ref} = start_interrupter(Connection, self()),
    try Run()
    after
        Pid ! stop,
        receive {'DOWN', Ref, process, Pid, _} -> ok end
    end.

start_interrupter(Connection, Owner) ->
    spawn_monitor(fun() ->
        Ref = monitor(process, Owner),
        interrupt_loop(Connection, Ref)
    end).

interrupt_loop(Connection, OwnerRef) ->
    receive
        stop -> ok;
        {'DOWN', OwnerRef, process, _, _} -> ok
    after 1 ->
        gleam_sql_ffi:interrupt(Connection),
        interrupt_loop(Connection, OwnerRef)
    end.

interrupter_owner_death(Connection) ->
    Owner = spawn(fun() -> receive stop -> ok end end),
    {Pid, Ref} = start_interrupter(Connection, Owner),
    try
        exit(Owner, kill),
        receive {'DOWN', Ref, process, Pid, normal} -> true
        after 1000 -> erlang:error(interrupter_leaked)
        end
    after
        exit(Owner, kill),
        exit(Pid, kill)
    end.

other_process(Run) ->
    Parent = self(),
    Ref = make_ref(),
    spawn(fun() -> Parent ! {Ref, Run()} end),
    receive {Ref, Result} -> Result
    after 1000 -> erlang:error(test_timeout)
    end.
