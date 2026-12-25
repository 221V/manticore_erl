-module(manticore_table).

%% Documents and structure of one table, similar to the Table class of manticoresearch-php.
%% Doc is a map, vectors and multi-value attributes are lists.

-export([
  search/3,
  get_document/3,
  get_documents/3,
  add_document/3, add_document/4,
  add_documents/3,
  replace_document/4,
  replace_document_part/4,
  replace_documents/3,
  update_document/4,
  update_documents/4,
  delete_document/3,
  delete_documents_by_ids/3,
  delete_documents/3
]).

-export([
  create/3, create/4, create/5,
  drop/2, drop/3,
  exists/2,
  describe/2,
  status/2,
  settings/2,
  show_create/2,
  truncate/2,
  optimize/2, optimize/3,
  flush/2,
  flush_ramchunk/2,
  add_column/4,
  drop_column/3,
  import/3,
  percolate/3
]).


%% {ok, Response}, see manticore_result
search(C, Table, Query) ->
  manticore_search:get(manticore_search:search(Query, manticore_search:new(C, Table))).

%% {ok, Hit} | not_found | {error, _}
get_document(C, Table, Id) ->
  case manticore:search(C, #{table => t(Table), query => manticore_query:equals(id, Id)}) of
    {ok, Response} ->
      case manticore_result:hits(Response) of
        [Hit | _] -> {ok, Hit};
        [] -> not_found
      end;
    Error -> Error
  end.

%% {ok, [Hit]}
get_documents(_C, _Table, []) -> {ok, []};
get_documents(C, Table, Ids) ->
  case manticore:search(C, #{table => t(Table), limit => length(Ids), query => manticore_query:in(id, Ids)}) of
    {ok, Response} -> {ok, manticore_result:hits(Response)};
    Error -> Error
  end.


%% Manticore makes the id, returns {ok, Id}
add_document(C, Table, Doc) -> add_document(C, Table, Doc, 0).
add_document(C, Table, Doc, Id) -> written_id(manticore:insert(C, #{table => t(Table), id => Id, doc => Doc})).

%% Docs with 'id' key or without it
add_documents(C, Table, Docs) -> bulk(C, insert, Table, Docs).

%% insert or replace the whole document
replace_document(C, Table, Doc, Id) -> written_id(manticore:replace(C, #{table => t(Table), id => Id, doc => Doc})).

%% replace only given fields of the document
replace_document_part(C, Table, Doc, Id) -> manticore:partial_replace(C, Table, Id, Doc).

replace_documents(C, Table, Docs) -> bulk(C, replace, Table, Docs).

%% attributes only, returns {ok, Response} with <<"updated">>
update_document(C, Table, Doc, Id) -> manticore:update(C, #{table => t(Table), id => Id, doc => Doc}).
update_documents(C, Table, Doc, Query) -> manticore:update(C, #{table => t(Table), doc => Doc, query => Query}).

delete_document(C, Table, Id) -> manticore:delete(C, #{table => t(Table), id => Id}).
delete_documents_by_ids(_C, _Table, []) -> {ok, #{<<"deleted">> => 0}};
delete_documents_by_ids(C, Table, Ids) -> manticore:delete(C, #{table => t(Table), query => manticore_query:in(id, Ids)}).
%% Query is a part from manticore_query
delete_documents(C, Table, Query) -> manticore:delete(C, #{table => t(Table), query => Query}).

bulk(C, Operation, Table, Docs) ->
  manticore:bulk(C, [ #{Operation => bulk_item(t(Table), Doc)} || Doc <- Docs ]).

bulk_item(Table, #{id := Id} = Doc)       -> #{table => Table, id => Id, doc => maps:remove(id, Doc)};
bulk_item(Table, #{<<"id">> := Id} = Doc) -> #{table => Table, id => Id, doc => maps:remove(<<"id">>, Doc)};
bulk_item(Table, Doc)                     -> #{table => Table, doc => Doc}.

written_id({ok, #{<<"id">> := Id}})  -> {ok, Id};
written_id({ok, #{<<"_id">> := Id}}) -> {ok, Id};
written_id(Result) -> Result.


%% Columns: [{title, text}, {price, float}, {tags, multi64}, {vec, {float_vector, "knn_type='hnsw' knn_dims='4' ..."}},
%%           {vec, {float_vector, [{knn_type, hnsw}, {knn_dims, 4}, {hnsw_similarity, l2}]}},
%%           {body, {text, [indexed, stored]}}]
%% Settings: [{morphology, stem_en}, {min_infix_len, 2}]
%% Opts: #{silent => true} -- if not exists
create(C, Table, Columns) -> create(C, Table, Columns, []).
create(C, Table, Columns, Settings) -> create(C, Table, Columns, Settings, #{}).
create(C, Table, Columns, Settings, Opts) ->
  IfNotExists = case Opts of #{silent := true} -> <<"IF NOT EXISTS ">>; _ -> <<>> end,
  Cols = lists:join(<<", ">>, [ [<<"`">>, t(Name), <<"` ">>, column_type(Type)] || {Name, Type} <- Columns ]),
  ColsSql = case Columns of [] -> <<>>; _ -> [<<"(">>, Cols, <<")">>] end,
  ddl(C, [<<"CREATE TABLE ">>, IfNotExists, t(Table), ColsSql,
    [ [<<" ">>, t(K), <<"=">>, manticore:quote(V)] || {K, V} <- Settings ]]).

column_type({Type, Options}) when is_list(Options), is_tuple(hd(Options)); is_atom(hd(Options)) ->
  [t(Type), [ [<<" ">>, column_option(O)] || O <- Options ]];
column_type({Type, Options}) -> [t(Type), <<" ">>, manticore:to_bin(Options)];
column_type(Type) -> t(Type).

column_option({K, V}) -> [t(K), <<"=">>, manticore:quote(V)];
column_option(K) -> t(K).

drop(C, Table) -> drop(C, Table, #{}).
drop(C, Table, #{silent := true}) -> ddl(C, [<<"DROP TABLE IF EXISTS ">>, t(Table)]);
drop(C, Table, _) -> ddl(C, [<<"DROP TABLE ">>, t(Table)]).

%% true | false | {error, _}
exists(C, Table) ->
  case manticore:sql_rows(C, [<<"SHOW TABLES LIKE ">>, manticore:quote(Table)]) of
    {ok, Rows} -> Rows =/= [];
    Error -> Error
  end.

describe(C, Table) -> manticore:sql_rows(C, [<<"DESCRIBE ">>, t(Table)]).
status(C, Table) -> variables(manticore:sql_rows(C, [<<"SHOW TABLE ">>, t(Table), <<" STATUS">>])).
settings(C, Table) -> variables(manticore:sql_rows(C, [<<"SHOW TABLE ">>, t(Table), <<" SETTINGS">>])).

show_create(C, Table) ->
  case manticore:sql_rows(C, [<<"SHOW CREATE TABLE ">>, t(Table)]) of
    {ok, [#{<<"Create Table">> := Sql} | _]} -> {ok, Sql};
    {ok, _} -> not_found;
    Error -> Error
  end.

truncate(C, Table) -> ddl(C, [<<"TRUNCATE TABLE ">>, t(Table)]).
optimize(C, Table) -> optimize(C, Table, #{}).
optimize(C, Table, #{sync := true}) -> ddl(C, [<<"OPTIMIZE TABLE ">>, t(Table), <<" OPTION sync=1">>]);
optimize(C, Table, _) -> ddl(C, [<<"OPTIMIZE TABLE ">>, t(Table)]).
flush(C, Table) -> ddl(C, [<<"FLUSH TABLE ">>, t(Table)]).
flush_ramchunk(C, Table) -> ddl(C, [<<"FLUSH RAMCHUNK ">>, t(Table)]).
add_column(C, Table, Name, Type) -> ddl(C, [<<"ALTER TABLE ">>, t(Table), <<" ADD COLUMN `">>, t(Name), <<"` ">>, column_type(Type)]).
drop_column(C, Table, Name) -> ddl(C, [<<"ALTER TABLE ">>, t(Table), <<" DROP COLUMN `">>, t(Name), <<"`">>]).
import(C, Table, Path) -> ddl(C, [<<"IMPORT TABLE ">>, t(Table), <<" FROM ">>, manticore:quote(Path)]).

%% for tables with type='pq': which stored queries match Doc (or list of docs)
percolate(C, Table, Docs) ->
  manticore:request(C, [<<"/pq/">>, t(Table), <<"/search">>], #{query => manticore_query:percolate(Docs)}).


ddl(C, Sql) ->
  case manticore:sql(C, Sql, raw) of
    {ok, _} -> ok;
    Error -> Error
  end.

%% [{Variable_name, Value}] -> map
variables({ok, Rows}) ->
  {ok, maps:from_list([ {K, V} || #{<<"Variable_name">> := K, <<"Value">> := V} <- Rows ])};
variables(Error) -> Error.

t(Name) -> manticore:to_bin(Name).
