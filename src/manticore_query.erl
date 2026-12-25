-module(manticore_query).

%% Parts of a json query, use them with manticore_search:search/2, filter/2
%% or as #{query => ..} of manticore:search/2, delete/2, update/2

-export([
  query_string/1,
  match/1, match/2,
  match_phrase/1, match_phrase/2,
  equals/2,
  in/2,
  range/2,
  geo_distance/1,
  must/1, must_not/1, should/1,
  bool/1,
  knn/3,
  percolate/1,
  join/4, join/5
]).


query_string(Text) -> #{query_string => manticore:to_bin(Text)}.

match(Text) -> match(<<"*">>, Text).
match(Fields, Text) -> #{match => #{Fields => manticore:to_bin(Text)}}. %% Fields: title | <<"title,description">> | <<"*">>

match_phrase(Text) -> match_phrase(<<"*">>, Text).
match_phrase(Fields, Text) -> #{match_phrase => #{Fields => manticore:to_bin(Text)}}.

equals(Attr, Value) -> #{equals => #{Attr => Value}}.

in(Attr, Values) when is_list(Values) -> #{in => #{Attr => Values}}.

range(Attr, Range) when is_map(Range) -> #{range => #{Attr => Range}}. %% #{gte => 1, lt => 5}

%% #{anchor => {Lat, Lon}, source => {lat_attr, lon_attr}, distance => <<"100 km">>, type => adaptive | haversine}
geo_distance(#{anchor := {Lat, Lon}, source := {LatAttr, LonAttr}, distance := Distance} = Args) ->
  #{geo_distance => #{
    distance_type => maps:get(type, Args, adaptive),
    location_anchor => #{lat => Lat, lon => Lon},
    location_source => <<(manticore:to_bin(LatAttr))/binary, ",", (manticore:to_bin(LonAttr))/binary>>,
    distance => manticore:to_bin(Distance)
  }}.

must(List)     -> bool(#{must => List}).
must_not(List) -> bool(#{must_not => List}).
should(List)   -> bool(#{should => List}).
bool(Map)      -> #{bool => Map}.


%% value for the "knn" key.
%% Target: document id | vector [float()] | {text, <<"..">>} (for tables with auto embeddings, MODEL_NAME)
%% K: count of documents or undefined
knn(Field, Target, K) ->
  Knn = case Target of
    Id when is_integer(Id)      -> #{field => Field, doc_id => Id};
    Vector when is_list(Vector) -> #{field => Field, query_vector => Vector};
    {text, Text}                -> #{field => Field, query => manticore:to_bin(Text)}
  end,
  case K of
    undefined -> Knn;
    _ -> Knn#{k => K}
  end.

%% Doc or list of docs
percolate(Docs) when is_list(Docs) -> #{percolate => #{documents => Docs}};
percolate(Doc) -> #{percolate => #{document => Doc}}.


%% Type: inner | left, LeftField belongs to the main table (its name is added by manticore_search)
join(Type, Table, LeftField, RightField) -> join(Type, Table, LeftField, RightField, #{}).

%% Opts: #{left_type => int | string, query => full-text query for the joined table}
join(Type, Table, LeftField, RightField, Opts) when Type =:= inner; Type =:= left ->
  Left = case Opts of
    #{left_type := T} -> #{field => LeftField, type => T};
    _ -> #{field => LeftField}
  end,
  Join = #{type => Type, table => Table, on => [
    #{left => Left, operator => eq, right => #{field => RightField, table => Table}}
  ]},
  case Opts of
    #{query := Query} -> Join#{query => Query};
    _ -> Join
  end.
