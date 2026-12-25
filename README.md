Erlang driver (client) for Manticore Search
==================================================

This README also available [in ukrainian](README_uk.md).  

HTTP JSON client (port 9308), functionally equivalent to [manticoresearch-php](https://github.com/manticoresoftware/manticoresearch-php) 4.0.1.
Tested with Manticore Search 32.1.3 + Buddy 4.4.11 (with erlang 25).

Dependencies: `pooler` (connection pool), `cowlib` (HTTP parsing), `jsone` (JSON).
Connections are keep-alive and are opened on the first request, so the application starts even without Manticore running.

Connection
----------

The library directory in the project must be named `manticore`, same as the application:

```sh
git clone <address of this repository> deps/manticore
```

Or in the project's `rebar.config` (mad or rebar3), with your repository address:

```erlang
{manticore, ".*", {git, "<address of this repository>", {branch, "master"}}}
```

```erlang
{ok, C} = manticore:start(my_client, #{
  hosts => [#{host => "127.0.0.1", port => 9308}],
  pool_init => 5, pool_max => 50
}).
```

`C` is the atom `my_client`; it can be used from any process. To stop: `manticore:stop(my_client)`.

| parameter | default | |
|---|---|---|
| `hosts` | `[#{host => "127.0.0.1", port => 9308}]` | also `path`, `scheme => https`, `ssl_options`, `username`, `password`, `headers => [{<<"authorization">>, <<"Bearer ..">>}]` |
| `strategy` | `static_round_robin` | the same node as long as it is alive; `round_robin` -- in turn; `random` |
| `retries` | number of nodes | how many nodes to try if there is no connection |
| `timeout`, `connect_timeout` | 30000, 5000 | ms |
| `pool_init`, `pool_max`, `pool_queue`, `pool_timeout` | 5, 50, 200, 5000 | pool per node; `pool_timeout` -- how long to wait for a free connection, ms |

A node that could not be connected to is skipped for 5 seconds. After `timeout` the request is not retried: it may still be executing.

Results
-------

All functions return `{ok, Response}` (a map with binary keys) or

* `{error, {response, HttpStatus, Message, Response}}` -- an error from Manticore;
* `{error, {connection, Reason}}` -- no node responded, or `timeout`;
* `{error, no_free_connection}` -- all pool connections are busy.

Tables and documents
--------------------

```erlang
ok = manticore_table:create(C, products,
  [{title, {text, [indexed, stored]}}, {price, float}, {tags, multi64}, {category_id, integer}],
  [{morphology, stem_en}, {min_infix_len, 2}],
  #{silent => true}).                                             % IF NOT EXISTS

{ok, 1}  = manticore_table:add_document(C, products, #{title => <<"Red ball">>, price => 1.5, tags => [1, 2]}, 1).
{ok, Id} = manticore_table:add_document(C, products, #{title => <<"Blue ball">>, price => 2}).  % Manticore generates the id (64 bits)

%% many documents in one request (/bulk)
{ok, _} = manticore_table:replace_documents(C, products, [
  #{id => 3, title => <<"Car">>, price => 9}, #{id => 4, title => <<"Dice">>, price => 1}]).

{ok, Hit} = manticore_table:get_document(C, products, 3).         % or not_found
<<"Car">> = manticore_result:get(title, Hit).

{ok, _} = manticore_table:update_document(C, products, #{price => 10}, 3).                % attributes only
{ok, _} = manticore_table:replace_document_part(C, products, #{title => <<"Bus">>}, 3).   % full-text fields too, Buddy required
{ok, _} = manticore_table:delete_document(C, products, 3).
{ok, _} = manticore_table:delete_documents(C, products, manticore_query:range(id, #{gt => 100})).
```

There are also `drop`, `exists`, `describe`, `status`, `settings`, `show_create`, `truncate`, `optimize`, `flush`, `flush_ramchunk`, `add_column`, `drop_column`, `import`.

Search
------

`manticore_search` is a query builder; the search itself is passed as the last argument:

```erlang
S = manticore_search:build(manticore_search:new(C, products), [
  {search, <<"ball">>},             % query_string, with full-text search operators
  {filter, price, lte, 100},        % equals, in, range, gte, gt, lte, lt
  {filter, tags, in, [1, 2]},
  {not_filter, id, 7},
  {sort, price, desc},
  {facet, category_id, #{limit => 10}},
  {highlight, [title]},
  {limit, 20}
]),
{ok, R} = manticore_search:get(S),
Total  = manticore_result:total(R),
Titles = [ manticore_result:get(title, H) || H <- manticore_result:hits(R) ],
Counts = manticore_result:facet(category_id, R).                  % [{Value, Count}]
```

The same with function calls: `manticore_search:limit(20, manticore_search:search(<<"ball">>, manticore_search:new(C, products)))`.  
`manticore_search:compile(S)` returns the request body without executing it. Any other request key is added with `param/3`.

Escape user text that should not contain operators: `manticore:escape_match(Text)`.

Pagination (scroll):

```erlang
{ok, P1} = manticore_search:get(manticore_search:option(scroll, true, S)),
Token = manticore_result:scroll(P1),                               % undefined if there is nothing further
{ok, P2} = manticore_search:get(manticore_search:option(scroll, Token, S)).
```

Fuzzy search (Buddy, a table with `min_infix_len`): `{option, fuzzy, 1}`.

Vector and hybrid search:

```erlang
{knn, vector_field, 5, 10}                    % similar to the document with id = 5
{knn, vector_field, [0.1, 0.2, 0.3], 10}      % by vector
{knn, vector_field, {text, <<"dice game">>}}  % text, if the table was created with MODEL_NAME
```

If `search`, `match`, or `phrase` is used together with `knn`, it is a hybrid search (Manticore 25+); results are merged with `fusion_method = rrf`.

SQL and other
-------------

```erlang
{ok, Rows} = manticore:sql_rows(C, [<<"SELECT id, price FROM products WHERE MATCH(">>, manticore:quote(Text), <<")">>]).
{ok, Response} = manticore:sql(C, <<"SHOW META">>, raw).

{ok, Rows} = manticore:autocomplete(C, products, <<"bal">>, #{limit => 5}).  % Buddy
{ok, Rows} = manticore:suggest(C, products, <<"bal">>).
{ok, Rows} = manticore:keywords(C, products, <<"red balls">>, #{stats => true}).
```

* `manticore:search/insert/replace/update/delete/bulk/request` -- requests with an arbitrary body, as in the PHP `Client`;
* `manticore_pq` -- percolate tables, `manticore_nodes` -- server status and variables, `manticore_cluster` -- replication.

PHP correspondence
------------------

| PHP | Erlang |
|---|---|
| `new Client([...])` | `manticore:start/2` |
| `$client->table('t')->addDocument(...)` | `manticore_table:add_document(C, t, ...)` |
| `$client->tables()->status(...)` | `manticore_table:status(C, t)` |
| `new Search($client)`, `->filter()`, `->get()` | `manticore_search:new/2`, `filter`, `get/1` |
| `new BoolQuery()`, `new MatchQuery()`, ... | `manticore_query:must/1`, `match/2`, ... |
| `ResultSet`, `ResultHit` | `manticore_result` |
| `Nodes`, `Cluster`, `Pq` | `manticore_nodes`, `manticore_cluster`, `manticore_pq` |

Tests
-----

`DEPS` is the directory with the built `jsone`, `cowlib`, `pooler`, for example `deps` of your_app after `make`:

```sh
make test DEPS=../your_app/deps
make test DEPS=../your_app/deps MANTICORE_TEST=127.0.0.1:9308 # with a real server
```

Without `MANTICORE_TEST`, only tests that do not need a server are run.  
Cluster commands (`manticore_cluster`) have not been tested on a real cluster.

todo
-----
test with latest erlang
