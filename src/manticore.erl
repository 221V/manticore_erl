-module(manticore).

%% Manticore Search HTTP JSON client, API is similar to manticoresearch-php Client.
%%
%% {ok, C} = manticore:start(my_client, #{hosts => [#{host => "127.0.0.1", port => 9308}]}),
%% {ok, Response} = manticore:search(C, #{table => products, query => #{match => #{<<"*">> => <<"find me">>}}}).
%%
%% All functions return
%%   {ok, Response}  -- decoded json (maps with binary keys)
%%   {error, {response, HttpStatus, Message, Response}} -- Manticore has returned an error
%%   {error, {connection, Reason}}   -- no connection to all nodes, timeout
%%   {error, no_free_connection}     -- all connections of the pool are busy

-export([
  start/2,
  stop/1
]).

-export([
  search/2,
  insert/2,
  replace/2,
  partial_replace/4,
  update/2,
  delete/2,
  bulk/2,
  sql/2,
  sql/3,
  sql_rows/2,
  suggest/3, suggest/4,
  keywords/3, keywords/4,
  autocomplete/3, autocomplete/4,
  explain_query/3,
  request/3,
  request/5
]).

-export([
  rows/1,
  error_message/1,
  quote/1,
  escape_match/1,
  to_bin/1
]).

-define(JSON, <<"application/json">>).
-define(NDJSON, <<"application/x-ndjson">>).
-define(FORM, <<"application/x-www-form-urlencoded">>).

-type client() :: atom().
-type error() :: {response, integer(), binary(), term()} | {connection, term()} | no_free_connection | {bad_json, integer(), binary()}.
-type result() :: {ok, term()} | {error, error()}.
-export_type([client/0, error/0, result/0]).


%% Config:
%%   hosts        => [#{host, port, path, scheme (http|https), username, password, headers => [{Name, Value}]}]
%%   strategy     => static_round_robin | round_robin | random    (default static_round_robin)
%%   retries      => how many nodes to try                        (default: count of hosts)
%%   timeout      => ms, whole request                            (default 30000)
%%   connect_timeout => ms                                        (default 5000)
%%   pool_init, pool_max, pool_queue => connections for each node (default 5, 50, 200)
%%   pool_timeout => ms, how long to wait for a free connection   (default 5000)
-spec start(client(), map()) -> {ok, client()} | {error, already_started}.
start(Name, Config) -> manticore_pool:start(Name, Config).

-spec stop(client()) -> ok | {error, not_started}.
stop(Name) -> manticore_pool:stop(Name).


-spec search(client(), map()) -> result().
search(C, Body) -> request(C, <<"/search">>, Body).

%% #{table => T, id => 1, doc => #{..}}, without id (or 0) Manticore makes id by itself
-spec insert(client(), map()) -> result().
insert(C, Body) -> request(C, <<"/insert">>, Body).

-spec replace(client(), map()) -> result().
replace(C, Body) -> request(C, <<"/replace">>, Body).

%% changes only given fields (full-text fields too)
-spec partial_replace(client(), iodata() | atom(), integer(), map()) -> result().
partial_replace(C, Table, Id, Doc) ->
  request(C, [<<"/">>, to_bin(Table), <<"/_update/">>, integer_to_binary(Id)], #{doc => Doc}).

%% changes attributes only
-spec update(client(), map()) -> result().
update(C, Body) -> request(C, <<"/update">>, Body).

-spec delete(client(), map()) -> result().
delete(C, Body) -> request(C, <<"/delete">>, Body).

%% [#{insert => #{table => T, id => 1, doc => #{}}}, #{replace => ..}, #{update => ..}, #{delete => ..}]
-spec bulk(client(), [map()]) -> result().
bulk(_C, []) -> {ok, #{<<"items">> => [], <<"errors">> => false}};
bulk(C, Operations) ->
  request(C, <<"POST">>, <<"/bulk">>, ?NDJSON, [ [jsone:encode(Op), "\n"] || Op <- Operations ]).

%% only SELECT, response is the same as for search
-spec sql(client(), iodata()) -> result().
sql(C, Query) ->
  request(C, <<"POST">>, <<"/sql">>, ?FORM, [<<"query=">>, cow_qs:urlencode(to_bin(Query))]).

%% any query, response is [#{columns, data, total, error, warning}]
-spec sql(client(), iodata(), raw) -> result().
sql(C, Query, raw) ->
  request(C, <<"POST">>, <<"/sql">>, ?FORM, [<<"mode=raw&query=">>, cow_qs:urlencode(to_bin(Query))]).

%% any query, response is the list of rows
-spec sql_rows(client(), iodata()) -> {ok, [map()]} | {error, error()}.
sql_rows(C, Query) ->
  case sql(C, Query, raw) of
    {ok, Response} -> {ok, rows(Response)};
    Error -> Error
  end.


%% corrections for the word
suggest(C, Table, Word) -> suggest(C, Table, Word, #{}).
suggest(C, Table, Word, Options) -> call(C, <<"SUGGEST">>, Table, Word, Options).

%% how the query is tokenized
keywords(C, Table, Query) -> keywords(C, Table, Query, #{}).
keywords(C, Table, Query, Options) -> call(C, <<"KEYWORDS">>, Table, Query, Options).

%% completions for the last word, it needs Manticore Buddy and a table with min_infix_len
autocomplete(C, Table, Query) -> autocomplete(C, Table, Query, #{}).
autocomplete(C, Table, Query, Options) ->
  case request(C, <<"/autocomplete">>, #{table => to_bin(Table), query => to_bin(Query), options => Options}) of
    {ok, Response} -> {ok, rows(Response)};
    Error -> Error
  end.

explain_query(C, Table, Query) ->
  sql_rows(C, [<<"EXPLAIN QUERY ">>, to_bin(Table), <<" ">>, quote(Query)]).

call(C, Name, Table, Text, Options) ->
  Opts = [ [<<", ">>, option_value(V), <<" AS ">>, to_bin(K)] || {K, V} <- maps:to_list(Options) ],
  sql_rows(C, [<<"CALL ">>, Name, <<"(">>, quote(Text), <<", ">>, quote(Table), Opts, <<")">>]).

option_value(V) when is_integer(V); is_float(V) -> to_bin(V);
option_value(true) -> <<"1">>;
option_value(false) -> <<"0">>;
option_value(V) -> quote(V).


%% any endpoint
-spec request(client(), iodata(), term()) -> result().
request(C, Path, Body) -> request(C, <<"POST">>, Path, ?JSON, jsone:encode(Body)).

-spec request(client(), binary(), iodata(), binary(), iodata()) -> result().
request(C, Method, Path, ContentType, Body) ->
  case manticore_pool:request(C, Method, Path, ContentType, Body) of
    {ok, Status, RespBody} -> decode(Status, RespBody);
    Error -> Error
  end.

decode(Status, <<>>) when Status < 400 -> {ok, #{}};
decode(Status, RespBody) ->
  case jsone:try_decode(RespBody) of
    {ok, Response, _} ->
      case error_message(Response) of
        undefined when Status < 400 -> {ok, Response};
        undefined -> {error, {response, Status, RespBody, Response}};
        Message   -> {error, {response, Status, Message, Response}}
      end;
    _ when Status >= 400 -> {error, {response, Status, RespBody, undefined}};
    _ -> {error, {bad_json, Status, RespBody}}
  end.


%% rows of a raw sql response
rows([#{<<"data">> := Rows} | _]) -> Rows;
rows(#{<<"data">> := Rows}) -> Rows;
rows(_) -> [].

%% error in any kind of response or undefined
error_message(#{<<"error">> := E}) when E =/= <<>>, E =/= null -> error_text(E);
error_message(#{<<"errors">> := true, <<"items">> := Items} = R) ->
  case [ E || Item <- Items, {_, #{<<"error">> := E}} <- maps:to_list(Item) ] of
    [E | _] -> error_text(E);
    [] -> jsone:encode(R)
  end;
error_message(#{<<"errors">> := E}) when E =/= false, E =/= null, E =/= <<>>, E =/= [] -> error_text(E);
error_message([H | T]) ->
  case error_message(H) of
    undefined -> error_message(T);
    E -> E
  end;
error_message(_) -> undefined.

error_text(E) when is_binary(E) -> E;
error_text(#{<<"reason">> := R}) when is_binary(R) -> R;
error_text(#{<<"type">> := R}) when is_binary(R) -> R;
error_text(E) -> jsone:encode(E).


%% string for sql: a'b -> 'a\'b'
quote(Value) ->
  <<"'", (<< <<(quote_char(C))/binary>> || <<C>> <= to_bin(Value) >>)/binary, "'">>.

quote_char($')  -> <<"\\'">>;
quote_char($\\) -> <<"\\\\">>;
quote_char(0)   -> <<>>;
quote_char(C)   -> <<C>>.

%% escape operators of the full-text query syntax, use it for the text typed by user
escape_match(Text) ->
  << <<(escape_match_char(C))/binary>> || <<C>> <= to_bin(Text) >>.

escape_match_char(C) when C =:= $\\; C =:= $(; C =:= $); C =:= $|; C =:= $-; C =:= $!; C =:= $@; C =:= $~;
                          C =:= $"; C =:= $&; C =:= $/; C =:= $^; C =:= $$; C =:= $=; C =:= $< -> <<$\\, C>>;
escape_match_char(C) -> <<C>>.


to_bin(X) when is_binary(X)  -> X;
to_bin(X) when is_atom(X)    -> atom_to_binary(X, utf8);
to_bin(X) when is_integer(X) -> integer_to_binary(X);
to_bin(X) when is_float(X)   -> float_to_binary(X, [{decimals, 10}, compact]);
to_bin(X) when is_list(X)    -> unicode:characters_to_binary(X).
