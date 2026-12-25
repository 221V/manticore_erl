-module(manticore_result).

%% Access to a response of manticore:search/2 and manticore_search:get/1

-export([
  hits/1,
  total/1,
  count/1,
  took/1,
  timed_out/1,
  scroll/1,
  profile/1,
  facets/1,
  facet/2
]).

-export([
  id/1,
  score/1,
  knn_dist/1,
  highlight/1,
  source/1,
  get/2,
  get/3
]).


hits(#{<<"hits">> := #{<<"hits">> := Hits}}) -> Hits;
hits(_) -> [].

total(#{<<"hits">> := #{<<"total">> := Total}}) -> Total;
total(_) -> 0.

count(Response) -> length(hits(Response)).

took(Response) -> maps:get(<<"took">>, Response, 0). %% ms

timed_out(Response) -> maps:get(<<"timed_out">>, Response, false).

%% token for option(scroll, Token, S) to get the next page
scroll(Response) ->
  case maps:get(<<"scroll">>, Response, undefined) of
    Token when is_binary(Token), Token =/= <<>> -> Token;
    _ -> undefined
  end.

profile(Response) -> maps:get(<<"profile">>, Response, undefined).

facets(Response) -> maps:get(<<"aggregations">>, Response, #{}).

%% [{Value, Count}]
facet(Name, Response) ->
  case maps:get(manticore:to_bin(Name), facets(Response), undefined) of
    #{<<"buckets">> := Buckets} -> [ {Key, Count} || #{<<"key">> := Key, <<"doc_count">> := Count} <- Buckets ];
    _ -> []
  end.


%% hit

id(#{<<"_id">> := Id}) when is_integer(Id) -> Id;
id(#{<<"_id">> := Id}) -> %% old versions return it as string, UUID ids are strings too
  try binary_to_integer(Id) catch _:_ -> Id end.

score(Hit) -> maps:get(<<"_score">>, Hit, undefined).
knn_dist(Hit) -> maps:get(<<"_knn_dist">>, Hit, undefined).
highlight(Hit) -> maps:get(<<"highlight">>, Hit, #{}).
source(Hit) -> maps:get(<<"_source">>, Hit, #{}).

get(Field, Hit) -> get(Field, Hit, undefined).
get(Field, Hit, Default) -> maps:get(manticore:to_bin(Field), source(Hit), Default).
