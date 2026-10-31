-module(irc_crypto_ffi).
-export([base64/1, unbase64/1, nonce/0, derive/4, hmac/3, digest/2, xor_bytes/2, equal/2]).
base64(Data) -> base64:encode(Data).
unbase64(Data) -> try {ok, base64:decode(Data)} catch _:_ -> {error, <<"invalid base64">>} end.
nonce() -> base64:encode(crypto:strong_rand_bytes(18)).
hash(sha256) -> sha256;
hash(sha512) -> sha512.
derive(H, Password, Salt, N) ->
    Hash = hash(H), Size = case Hash of sha256 -> 32; sha512 -> 64 end,
    crypto:pbkdf2_hmac(Hash, Password, Salt, N, Size).
hmac(H, Key, Data) -> crypto:mac(hmac, hash(H), Key, Data).
digest(H, Data) -> crypto:hash(hash(H), Data).
xor_bytes(A, B) -> crypto:exor(A, B).
equal(A, B) when byte_size(A) =:= byte_size(B) -> crypto:hash_equals(A, B);
equal(_, _) -> false.
