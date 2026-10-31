-module(gleam_data_test_ffi).
-export([reset/0, push/1, get/0, write_fixture/1, read_fixture/0]).
reset() -> put(gleam_data_test_calls, []), nil.
push(Value) -> put(gleam_data_test_calls, [Value | erlang:get(gleam_data_test_calls)]), nil.
get() -> lists:reverse(erlang:get(gleam_data_test_calls)).
write_fixture(Contents) ->
    case file:write_file("test/fixtures/barcodes.json", Contents) of
        ok -> {ok, nil};
        {error, _} -> {error, <<"cannot write barcode fixtures">>}
    end.
read_fixture() ->
    case file:read_file("test/fixtures/barcodes.json") of
        {ok, Contents} -> {ok, Contents};
        {error, _} -> {error, <<"cannot read barcode fixtures">>}
    end.
