-module(gleam_data_ffi).
-include_lib("yamerl/include/yamerl_nodes.hrl").
-export([json_decode/1, json_number/1, yaml_decode/1,
         random_index/1, random_like/2, identifier_name/1, identifier_shape/1,
         xml_decode/1, xml_qname/1, xml_pi_target/1, xml_text/1]).

json_decode(Input) ->
    try
        Tokens = json_tokens(Input, []),
        {Value, _, Rest} = json:decode(Input, ok, #{
            %% OTP normalises number spelling before invoking these callbacks.
            integer => fun(_) -> json_number end,
            float => fun(_) -> json_number end,
            object_finish => fun(Fields, Old) -> {{json_object, lists:reverse(Fields)}, Old} end
        }),
        case re:run(Rest, <<"^[ \\t\\r\\n]*$">>, [{capture, none}]) of
            match ->
                {Decoded, {[], _}} = json_value(Value, 128, {Tokens, 100000}),
                {ok, Decoded};
            _ -> {error, <<"extra input after JSON value">>}
        end
    catch _:_ -> {error, <<"invalid JSON">>}
    end.

json_number(Token) ->
    re:run(Token, <<"\\A-?(?:0|[1-9][0-9]*)(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\\z">>,
        [{capture, none}]) =:= match.

%% Scan only outside strings. OTP still validates the complete JSON grammar.
json_tokens(<<>>, Tokens) -> lists:reverse(Tokens);
json_tokens(<<$", Rest/binary>>, Tokens) -> json_tokens(json_string_end(Rest), Tokens);
json_tokens(<<C, _/binary>> = Input, Tokens) when C =:= $-; C >= $0, C =< $9 ->
    Length = json_number_length(Input, 0),
    <<Token:Length/binary, Rest/binary>> = Input,
    json_tokens(Rest, [Token | Tokens]);
json_tokens(<<_, Rest/binary>>, Tokens) -> json_tokens(Rest, Tokens).

json_string_end(<<$\\, _, Rest/binary>>) -> json_string_end(Rest);
json_string_end(<<$", Rest/binary>>) -> Rest;
json_string_end(<<_, Rest/binary>>) -> json_string_end(Rest);
json_string_end(<<>>) -> error(unterminated_json_string).

json_number_length(<<C, Rest/binary>>, Length)
        when C >= $0, C =< $9; C =:= $-; C =:= $+; C =:= $.; C =:= $e; C =:= $E ->
    json_number_length(Rest, Length + 1);
json_number_length(_, Length) -> Length.

json_value(_, Depth, {_, Budget}) when Depth =< 0; Budget =< 0 -> error(decoded_value_limit);
json_value(json_number, _, {[Token | Tokens], Budget}) ->
    {{number, Token}, {Tokens, Budget - 1}};
json_value({json_object, Fields}, Depth, {Tokens, Budget}) ->
    {Map, State} = lists:foldl(fun({Key, Child}, {Map, State}) ->
        {Value, Next} = json_value(Child, Depth - 1, State),
        {maps:put(Key, Value, Map), Next}
    end, {#{}, {Tokens, Budget - 1}}, Fields),
    {{object, Map}, State};
json_value(Items, Depth, {Tokens, Budget}) when is_list(Items) ->
    {Values, State} = lists:mapfoldl(fun(Child, State) ->
        json_value(Child, Depth - 1, State)
    end, {Tokens, Budget - 1}, Items),
    {{array, Values}, State};
json_value(Value, _, {Tokens, Budget}) -> {scalar(Value), {Tokens, Budget - 1}}.

yaml_decode(Input) ->
    try
        nomatch = re:run(Input, <<"(?m)^ *\\t">>, [{capture, none}]),
        {ok, _} = application:ensure_all_started(yamerl),
        %% yamerl 0.10 misconstructs collection anchors, so reject them explicitly.
        _ = yamerl_parser:string(Input, [{token_fun, fun(T) -> yaml_token(T, {{0, 0}, false}) end}]),
        Docs = yamerl_constr:string(unicode:characters_to_list(Input),
            [{str_node_as_binary, true}, {detailed_constr, true},
             {keep_duplicate_keys, true}, {schema, core}]),
        {ok, [value(D) || D <- Docs]}
    catch _:_ -> {error, <<"invalid or unsupported YAML">>}
    end.

yaml_token(Token, {LastCollection, Pending}) ->
    Name = element(1, Token),
    Position = {element(2, Token), element(3, Token)},
    Next = case Name of
        yamerl_collection_start when Pending -> error(unsupported_collection_anchor);
        yamerl_collection_start -> {Position, false};
        yamerl_anchor when Position < LastCollection -> error(unsupported_collection_anchor);
        yamerl_anchor -> {LastCollection, true};
        yamerl_scalar -> {LastCollection, false};
        _ -> {LastCollection, Pending}
    end,
    {ok, fun(T) -> yaml_token(T, Next) end}.

value(V) -> element(1, value(V, 128, 100000)).

value(_, Depth, Budget) when Depth =< 0; Budget =< 0 -> error(decoded_value_limit);
value(#yamerl_doc{root = Root}, Depth, Budget) -> value(Root, Depth, Budget);
value(#yamerl_seq{entries = Items}, Depth, Budget) -> value(Items, Depth, Budget);
value(#yamerl_map{pairs = Pairs}, Depth, Budget) ->
    {Map, Left} = lists:foldl(fun({#yamerl_str{text = K}, X}, {M, B}) ->
        false = maps:is_key(K, M),
        {Child, Next} = value(X, Depth - 1, B),
        {maps:put(K, Child, M), Next}
    end, {#{}, Budget - 1}, Pairs),
    {{object, Map}, Left};
value(V, Depth, Budget) when is_list(V) ->
    {Items, Left} = lists:mapfoldl(fun(X, B) -> value(X, Depth - 1, B) end, Budget - 1, V),
    {{array, Items}, Left};
value(V, Depth, Budget) when is_map(V) ->
    {Pairs, Left} = lists:mapfoldl(fun({K, X}, B) ->
        true = is_binary(K),
        {Child, Next} = value(X, Depth - 1, B),
        {{K, Child}, Next}
    end, Budget - 1, maps:to_list(V)),
    {{object, maps:from_list(Pairs)}, Left};
value(V, _, Budget) -> {scalar(V), Budget - 1}.

scalar(null) -> null;
scalar(#yamerl_null{}) -> null;
scalar(#yamerl_str{text = Text}) -> {text, Text};
scalar(#yamerl_bool{value = B}) -> {bool, B};
scalar(#yamerl_int{value = N}) -> scalar(N);
scalar(#yamerl_float{value = N}) -> scalar(N);
scalar(true) -> {bool, true};
scalar(false) -> {bool, false};
scalar({number, _} = V) -> V;
scalar(V) when is_binary(V) -> {text, V};
scalar(V) when is_integer(V) -> {number, integer_to_binary(V)};
scalar(V) when is_float(V) -> {number, float_to_binary(V, [short])};
scalar(nan) -> {number, <<"nan">>};
scalar(infinity) -> {number, <<"inf">>};
scalar(negative_infinity) -> {number, <<"-inf">>};
scalar('+inf') -> {number, <<"inf">>};
scalar('-inf') -> {number, <<"-inf">>};
scalar(_) -> error(unsupported_value).

random_index(Size) ->
    %% Rejection sampling avoids modulo bias.
    <<N:32>> = crypto:strong_rand_bytes(4),
    Limit = (1 bsl 32) - ((1 bsl 32) rem Size),
    case N < Limit of
        true -> N rem Size;
        false -> random_index(Size)
    end.

random_like(Original, Kind) ->
    try {ok, random_like_value(Original, Kind)}
    catch _:_ -> {error, <<"secure random generation failed">>}
    end.

random_like_value(Original, Kind) ->
    Chars = unicode:characters_to_list(Original),
    Out = case Kind of
        <<"uuid">> ->
            <<A:48, _:4, B:12, _:2, C:62>> = crypto:strong_rand_bytes(16),
            Hex = binary:encode_hex(<<A:48, 4:4, B:12, 2:2, C:62>>, lowercase),
            <<H1:8/binary, H2:4/binary, H3:4/binary, H4:4/binary, H5/binary>> = Hex,
            UUID = <<H1/binary, "-", H2/binary, "-", H3/binary, "-", H4/binary, "-", H5/binary>>,
            case Original =:= string:uppercase(Original) of
                true -> string:uppercase(UUID);
                false -> UUID
            end;
        <<"hex">> -> unicode:characters_to_binary([pick(case C >= $A andalso C =< $F of
            true -> "0123456789ABCDEF";
            false -> "0123456789abcdef"
        end) || C <- Chars]);
        <<"decimal">> -> decimal(Chars);
        _ -> unicode:characters_to_binary([random_char(C) || C <- Chars])
    end,
    Out.

decimal([$- | Digits]) -> <<"-", (decimal(Digits))/binary>>;
decimal([First | Rest]) ->
    Alphabet = case Rest of [] -> "0123456789"; _ -> "123456789" end,
    _ = First,
    list_to_binary([pick(Alphabet) | [pick("0123456789") || _ <- Rest]]).

pick(Alphabet) -> lists:nth(random_index(length(Alphabet)) + 1, Alphabet).
random_char(C) ->
    case re:run(<<C/utf8>>, <<"^\\p{Ll}$">>, [unicode, {capture, none}]) of
        match -> pick("abcdefghijklmnopqrstuvwxyz");
        _ -> case re:run(<<C/utf8>>, <<"^\\p{Lu}$">>, [unicode, {capture, none}]) of
            match -> pick("ABCDEFGHIJKLMNOPQRSTUVWXYZ");
            _ -> case re:run(<<C/utf8>>, <<"^\\p{Nd}$">>, [unicode, {capture, none}]) of
                match -> pick("0123456789");
                _ -> C
            end
        end
    end.

identifier_name(Name) ->
    re:run(Name, <<"^(?i:id|ids|uuid|uuids|identifier|identifiers)$|[^\\p{L}\\p{N}](?i:id|ids|uuid|uuids|identifier|identifiers)$|[A-Z](?i:d|ds|uid|uids|dentifier|dentifiers)$">>,
        [unicode, {capture, none}]) =:= match.

identifier_shape(Value) ->
    case re:run(Value, <<"(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$">>, [{capture, none}]) of
        match -> <<"uuid">>;
        _ -> case re:run(Value, <<"(?i)^[0-9a-f]{16,}$">>, [{capture, none}]) of
            match -> <<"hex">>;
            _ -> <<"like">>
        end
    end.

xml_qname(Name) ->
    case binary:split(Name, <<":">>, [global]) of
        [Local] -> xml_name(Local, false);
        [Prefix, Local] -> xml_name(Prefix, false) andalso xml_name(Local, false);
        _ -> false
    end.

xml_pi_target(Name) ->
    xml_name(Name, true) andalso string:lowercase(Name) =/= <<"xml">>.

%% XML 1.0 fifth-edition NameStartChar and NameChar, with optional colons.
xml_name(<<C/utf8, Rest/binary>>, Colons) ->
    xml_name_start(C, Colons) andalso xml_name_rest(Rest, Colons);
xml_name(_, _) -> false.

xml_name_rest(<<>>, _) -> true;
xml_name_rest(<<C/utf8, Rest/binary>>, Colons) ->
    (xml_name_start(C, Colons) orelse C =:= $- orelse C =:= $.
        orelse (C >= $0 andalso C =< $9) orelse C =:= 16#B7
        orelse (C >= 16#300 andalso C =< 16#36F)
        orelse (C >= 16#203F andalso C =< 16#2040))
        andalso xml_name_rest(Rest, Colons);
xml_name_rest(_, _) -> false.

xml_name_start(C, Colons) ->
    C =:= $_ orelse (Colons andalso C =:= $:)
    orelse (C >= $A andalso C =< $Z) orelse (C >= $a andalso C =< $z)
    orelse (C >= 16#C0 andalso C =< 16#D6)
    orelse (C >= 16#D8 andalso C =< 16#F6)
    orelse (C >= 16#F8 andalso C =< 16#2FF)
    orelse (C >= 16#370 andalso C =< 16#37D)
    orelse (C >= 16#37F andalso C =< 16#1FFF)
    orelse (C >= 16#200C andalso C =< 16#200D)
    orelse (C >= 16#2070 andalso C =< 16#218F)
    orelse (C >= 16#2C00 andalso C =< 16#2FEF)
    orelse (C >= 16#3001 andalso C =< 16#D7FF)
    orelse (C >= 16#F900 andalso C =< 16#FDCF)
    orelse (C >= 16#FDF0 andalso C =< 16#FFFD)
    orelse (C >= 16#10000 andalso C =< 16#EFFFF).

xml_text(<<>>) -> true;
xml_text(<<C/utf8, Rest/binary>>)
        when C =:= 9; C =:= 10; C =:= 13;
             C >= 16#20, C =< 16#D7FF;
             C >= 16#E000, C =< 16#FFFD;
             C >= 16#10000, C =< 16#10FFFF -> xml_text(Rest);
xml_text(_) -> false.

%% OTP mistakes leading xml-prefixed PI names for XML declarations.
xml_parser_input(<<16#EF, 16#BB, 16#BF, Rest/binary>>) ->
    <<16#EF, 16#BB, 16#BF, (xml_parser_input(Rest))/binary>>;
xml_parser_input(<<"<?xml", C/utf8, _/binary>> = Input) ->
    case xml_name_rest(<<C/utf8>>, true) of
        true -> <<" ", Input/binary>>;
        false -> Input
    end;
xml_parser_input(Input) -> Input.

xml_decode(Input) ->
    case binary:match(Input, <<0>>) of
        {_, _} -> {error, <<"XML NUL bytes are not supported">>};
        nomatch ->
            try
                State = {[], [], []},
                case xmerl_sax_parser:stream(xml_parser_input(Input),
                    [disallow_entities, {external_entities, none},
                     {event_fun, fun xml_event/3}, {event_state, State}]) of
                    {ok, {[], Nodes, []}, Rest} ->
                        true = string:trim(Rest) =:= <<>>,
                        Document = lists:reverse(Nodes),
                        [_] = [N || {element, _, _, _} = N <- Document],
                        {ok, {document, Document}};
                    _ -> {error, <<"invalid XML">>}
                end
            catch _:_ -> {error, <<"invalid XML">>}
            end
    end.

xml_event({startDTD, _, _, _}, _, _) -> error(unsupported_dtd);
xml_event({startPrefixMapping, Prefix, URI}, _, {Stack, Nodes, Pending}) ->
    Name = case Prefix of [] -> <<"xmlns">>; _ -> <<"xmlns:", (utf8(Prefix))/binary>> end,
    {Stack, Nodes, [{Name, utf8(URI)} | Pending]};
xml_event({startElement, _, _, QName, Attrs}, _, {Stack, Nodes, Pending}) ->
    Attributes = lists:reverse(Pending) ++ [{qname({P, L}), utf8(V)} || {_, P, L, V} <- Attrs],
    {[{qname(QName), Attributes, []} | Stack], Nodes, []};
xml_event({endElement, _, _, _}, _, {[{Name, Attrs, Children} | Stack], Nodes, []}) ->
    xml_add({element, Name, Attrs, lists:reverse(Children)}, {Stack, Nodes, []});
xml_event({characters, Text}, _, State) -> xml_add({content, utf8(Text)}, State);
xml_event({ignorableWhitespace, Text}, _, State) -> xml_add({content, utf8(Text)}, State);
xml_event({comment, Text}, _, State) -> xml_add({comment, utf8(Text)}, State);
xml_event({processingInstruction, Target, Data}, _, State) ->
    xml_add({instruction, utf8(Target), utf8(Data)}, State);
xml_event(_, _, State) -> State.

xml_add(Node, {[], Nodes, Pending}) -> {[], [Node | Nodes], Pending};
xml_add(Node, {[{Name, Attrs, Children} | Stack], Nodes, Pending}) ->
    {[{Name, Attrs, [Node | Children]} | Stack], Nodes, Pending}.

qname({[], Local}) -> utf8(Local);
qname({Prefix, Local}) -> <<(utf8(Prefix))/binary, ":", (utf8(Local))/binary>>.
utf8(Text) -> unicode:characters_to_binary(Text).
