-module(irc_server_ffi).
-export([salt/0, derive/2, equal/2, timestamp/0, now_ms/0, parse_time/1, decode_plain/1, mask_matches/2]).

salt() -> crypto:strong_rand_bytes(16).
derive(Password, Salt) -> crypto:pbkdf2_hmac(sha256, Password, Salt, 210000, 32).
equal(A, B) when byte_size(A) =:= byte_size(B) -> crypto:hash_equals(A, B);
equal(_, _) -> false.
timestamp() -> list_to_binary(calendar:system_time_to_rfc3339(erlang:system_time(millisecond), [{unit, millisecond}, {offset, "Z"}])).
now_ms() -> erlang:system_time(millisecond).
parse_time(Text) ->
    try {ok, calendar:rfc3339_to_system_time(binary_to_list(Text), [{unit, millisecond}])}
    catch _:_ -> {error, <<"Invalid RFC3339 timestamp">>} end.
decode_plain(Payload) ->
    try
        Decoded = base64:decode(Payload),
        Decoded = unicode:characters_to_binary(Decoded),
        [Authz, User, Password] = binary:split(Decoded, <<0>>, [global]),
        true = byte_size(User) > 0 andalso byte_size(Password) > 0,
        {ok, {Authz, User, Password}}
    catch _:_ -> {error, nil} end.

% Greedy wildcard matching avoids regular expression injection and backtracking.
mask_matches(Mask, Value) ->
    match(binary_to_list(gleam_irc:casefold(Mask)), binary_to_list(gleam_irc:casefold(Value)), none).
match([], [], _) -> true;
match([$* | M], V, _) -> match(M, V, {M, V});
match([$? | M], [_ | V], Star) -> match(M, V, Star);
match([C | M], [C | V], Star) -> match(M, V, Star);
match(_, _, {M, [_ | V]}) -> match(M, V, {M, V});
match(_, _, _) -> false.
