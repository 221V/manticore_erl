-module(manticore_pq).

%% Percolate tables: queries are stored, documents are searched

-export([
  add_query/3, add_query/4,
  search/3,
  delete_queries/3
]).

%% Query: #{query => manticore_query:match(title, <<"find me">>), filters => <<"price > 3">>, tags => [<<"a">>]}
add_query(C, Table, Query) -> manticore:request(C, [<<"/pq/">>, manticore:to_bin(Table), <<"/doc">>], Query).
add_query(C, Table, Query, Id) ->
  manticore:request(C, [<<"/pq/">>, manticore:to_bin(Table), <<"/doc/">>, integer_to_binary(Id)], Query).

search(C, Table, Docs) -> manticore_table:percolate(C, Table, Docs).

%% Body: #{id => [1, 2]} | #{tags => [<<"a">>]}
delete_queries(C, Table, Body) ->
  manticore:request(C, [<<"/pq/">>, manticore:to_bin(Table), <<"/_delete_by_query">>], Body).
