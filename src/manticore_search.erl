-module(manticore_search).

%% Builder of search queries, similar to the Search class of manticoresearch-php.
%%
%% S = manticore_search:new(my_client, products),
%% {ok, R} = manticore_search:get(
%%   manticore_search:limit(10,
%%   manticore_search:filter(price, lte, 100,
%%   manticore_search:search(<<"star wars">>, S)))).
%%
%% The search is the last argument, so lists:foldl can be used too:
%% manticore_search:build(S, [{search, <<"star wars">>}, {filter, price, lte, 100}, {sort, price, asc}, {limit, 10}])

-export([
  new/1, new/2,
  build/2,
  compile/1,
  get/1
]).

-export([
  table/2,
  source/2,
  search/2,
  match/2, match/3,
  phrase/2, phrase/3,
  distance/2,
  filter/2, filter/3, filter/4,
  or_filter/2, or_filter/3, or_filter/4,
  not_filter/2, not_filter/3, not_filter/4,
  knn/3, knn/4,
  join/2,
  limit/2,
  offset/2,
  max_matches/2,
  track_scores/2,
  sort/2, sort/3, sort/4,
  facet/2, facet/3, facet/4,
  multi_facet/3, multi_facet/4,
  expression/3,
  highlight/1, highlight/2, highlight/3,
  option/3,
  profile/1,
  param/3
]).

-record(search, {
  client,
  table,
  must     = [], %% reversed
  must_not = [],
  should   = [],
  knn,
  joins    = [],
  params   = #{}
}).


new(Client) -> #search{client = Client}.
new(Client, Table) -> #search{client = Client, table = manticore:to_bin(Table)}.

build(Search, Steps) ->
  lists:foldl(fun(Step, S) ->
    [F | Args] = case is_tuple(Step) of
      true  -> tuple_to_list(Step);
      false -> [Step]
    end,
    apply(?MODULE, F, Args ++ [S])
  end, Search, Steps).


table(Table, S) -> S#search{table = manticore:to_bin(Table)}.

%% list of fields | #{includes => [..], excludes => [..]}
source(Source, S) -> param('_source', Source, S).


%% text with full-text operators or a part from manticore_query
search(Query, S) when is_map(Query) -> filter(Query, S);
search(Text, S) -> filter(manticore_query:query_string(Text), S).

match(Text, S) -> filter(manticore_query:match(Text), S).
match(Fields, Text, S) -> filter(manticore_query:match(Fields, Text), S).

phrase(Text, S) -> filter(manticore_query:match_phrase(Text), S).
phrase(Fields, Text, S) -> filter(manticore_query:match_phrase(Fields, Text), S).

distance(Args, S) -> filter(manticore_query:geo_distance(Args), S).


%% AND
filter(Query, S) -> S#search{must = [Query | S#search.must]}.
filter(Attr, Value, S) -> filter(manticore_query:equals(Attr, Value), S).
filter(Attr, Op, Value, S) -> filter(condition(Attr, Op, Value), S).
%% OR
or_filter(Query, S) -> S#search{should = [Query | S#search.should]}.
or_filter(Attr, Value, S) -> or_filter(manticore_query:equals(Attr, Value), S).
or_filter(Attr, Op, Value, S) -> or_filter(condition(Attr, Op, Value), S).
%% NOT
not_filter(Query, S) -> S#search{must_not = [Query | S#search.must_not]}.
not_filter(Attr, Value, S) -> not_filter(manticore_query:equals(Attr, Value), S).
not_filter(Attr, Op, Value, S) -> not_filter(condition(Attr, Op, Value), S).

condition(Attr, Op, Value) when Op =:= equals; Op =:= '=' -> manticore_query:equals(Attr, Value);
condition(Attr, in, Values) -> manticore_query:in(Attr, Values);
condition(Attr, range, {From, To}) -> manticore_query:range(Attr, #{gte => From, lte => To});
condition(Attr, '>=', V) -> manticore_query:range(Attr, #{gte => V});
condition(Attr, '>',  V) -> manticore_query:range(Attr, #{gt => V});
condition(Attr, '<=', V) -> manticore_query:range(Attr, #{lte => V});
condition(Attr, '=<', V) -> manticore_query:range(Attr, #{lte => V});
condition(Attr, '<',  V) -> manticore_query:range(Attr, #{lt => V});
condition(Attr, Op, V) when Op =:= gte; Op =:= gt; Op =:= lte; Op =:= lt -> manticore_query:range(Attr, #{Op => V}).


%% Vector search. Without a full-text query all filters go to the knn filter.
%% With a full-text query it is a hybrid search: filters are used for both parts
%% and results are merged with option fusion_method = rrf (Manticore 25+)
knn(Field, Target, S) -> knn(Field, Target, undefined, S).
knn(Field, Target, K, S) -> S#search{knn = manticore_query:knn(Field, Target, K)}.

join(Join, S) -> S#search{joins = [Join | S#search.joins]}. %% from manticore_query:join/4,5

limit(N, S) -> param(limit, N, S).
offset(N, S) -> param(offset, N, S).
max_matches(N, S) -> param(max_matches, N, S).
track_scores(Bool, S) -> param(track_scores, Bool, S).
profile(S) -> param(profile, true, S).


%% sort(price, S), sort(price, desc, S), sort(tag_id, asc, min, S)
sort(Field, S) -> sort(Field, asc, S).
sort(Field, Direction, S) -> add_sort(#{Field => Direction}, S).
sort(Field, Direction, Mode, S) -> add_sort(#{Field => #{order => Direction, mode => Mode}}, S).

add_sort(Sort, #search{params = P} = S) -> S#search{params = P#{sort => maps:get(sort, P, []) ++ [Sort]}}.


facet(Field, S) -> facet(Field, Field, #{}, S).
facet(Field, Opts, S) -> facet(Field, Field, Opts, S).
%% Name: key in the result, Opts: #{limit => 10, sort => {<<"count(*)">>, desc}}
facet(Field, Name, Opts, S) -> add_agg(Name, facet_body(Field, Opts), S).

facet_body(Field, Opts) ->
  Terms = case Opts of
    #{limit := Limit} -> #{field => Field, size => Limit};
    _ -> #{field => Field}
  end,
  case Opts of
    #{sort := {SortField, Direction}} -> #{terms => Terms, sort => [#{SortField => Direction}]};
    _ -> #{terms => Terms}
  end.

%% facet by several fields
multi_facet(Name, Fields, S) -> multi_facet(Name, Fields, undefined, S).
multi_facet(Name, Fields, Limit, S) ->
  Composite = #{sources => [ #{F => #{terms => #{field => F}}} || F <- Fields ]},
  add_agg(Name, #{composite => case Limit of undefined -> Composite; _ -> Composite#{size => Limit} end}, S).

add_agg(Name, Agg, #search{params = P} = S) ->
  Aggs = maps:get(aggs, P, #{}),
  S#search{params = P#{aggs => Aggs#{Name => Agg}}}.


expression(Name, Expression, #search{params = P} = S) ->
  Fields = maps:get(script_fields, P, #{}),
  S#search{params = P#{script_fields => Fields#{Name => #{script => #{inline => manticore:to_bin(Expression)}}}}}.


highlight(S) -> param(highlight, #{}, S).
highlight(Fields, S) -> highlight(Fields, #{}, S).
%% Fields: [title, description], Opts: #{pre_tags => <<"<b>">>, post_tags => <<"</b>">>, limit => 200}
highlight([], Opts, S) -> param(highlight, Opts, S);
highlight(Fields, Opts, S) -> param(highlight, Opts#{fields => Fields}, S).

option(Name, Value, #search{params = P} = S) ->
  Options = maps:get(options, P, #{}),
  S#search{params = P#{options => Options#{Name => Value}}}.

%% any other key of the /search request
param(Name, Value, #search{params = P} = S) -> S#search{params = P#{Name => Value}}.


%% body for manticore:search/2
compile(#search{table = Table, params = Params, knn = Knn, joins = Joins} = S) ->
  Body = case Table of
    undefined -> Params;
    _ -> Params#{table => Table}
  end,
  Body2 = case Joins of
    [] -> Body;
    _  -> Body#{join => [ add_main_table(J, Table) || J <- lists:reverse(Joins) ]}
  end,
  Query = bool(S),
  case {Knn, Query, has_fulltext(S)} of
    {undefined, undefined, _} -> Body2;
    {undefined, _, _}         -> Body2#{query => Query};
    {_, undefined, _}         -> Body2#{knn => Knn};
    {_, _, false}             -> Body2#{knn => Knn#{filter => Query}};
    {_, _, true} ->
      Options = maps:merge(#{fusion_method => rrf}, maps:get(options, Params, #{})),
      Knn2 = case bool(without_fulltext(S)) of
        undefined -> Knn;
        Filter -> Knn#{filter => Filter}
      end,
      Body2#{query => Query, knn => Knn2, options => Options}
  end.

bool(#search{must = Must, must_not = MustNot, should = Should}) ->
  case [ {K, lists:reverse(L)} || {K, L} <- [{must, Must}, {must_not, MustNot}, {should, Should}], L =/= [] ] of
    [] -> undefined;
    Parts -> #{bool => maps:from_list(Parts)}
  end.

has_fulltext(#search{must = Must, should = Should}) -> lists:any(fun is_fulltext/1, Must ++ Should).

without_fulltext(#search{must = Must, should = Should} = S) ->
  S#search{
    must   = [ Q || Q <- Must, not is_fulltext(Q) ],
    should = [ Q || Q <- Should, not is_fulltext(Q) ]
  }.

is_fulltext(#{query_string := _}) -> true;
is_fulltext(#{match := _})        -> true;
is_fulltext(#{match_phrase := _}) -> true;
is_fulltext(#{match_all := _})    -> true;
is_fulltext(_)                    -> false.

add_main_table(#{on := On} = Join, Table) ->
  Join#{on => [ O#{left => L#{table => Table}} || #{left := L} = O <- On ]}.


%% run it, use manticore_result to read the response
get(#search{client = Client} = S) -> manticore:search(Client, compile(S)).
