Erlang драйвер (клієнт) до Manticore Search
=================================================

HTTP JSON клієнт (порт 9308), за можливостями аналогічний до [manticoresearch-php](https://github.com/manticoresoftware/manticoresearch-php) 4.0.1.
Перевірено з Manticore Search 32.1.3 + Buddy 4.4.11 (на erlang 25).

Залежності: `pooler` (пул з'єднань), `cowlib` (розбір HTTP), `jsone` (JSON).
З'єднання keep-alive, відкриваються при першому запиті, тому застосунок стартує і без запущеної Manticore.

Підключення
-----------

Каталог бібліотеки в проєкті має називатись `manticore`, як і застосунок:

```sh
git clone <адреса цього репозиторію> deps/manticore
```

Або в `rebar.config` проєкту (mad чи rebar3), з вашою адресою репозиторію:

```erlang
{manticore, ".*", {git, "<адреса цього репозиторію>", {branch, "master"}}}
```

```erlang
{ok, C} = manticore:start(my_client, #{
  hosts => [#{host => "127.0.0.1", port => 9308}],
  pool_init => 5, pool_max => 50
}).
```

`C` -- це атом `my_client`, його можна використовувати з будь-якого процесу. Зупинити: `manticore:stop(my_client)`.

| параметр | за замовчуванням | |
|---|---|---|
| `hosts` | `[#{host => "127.0.0.1", port => 9308}]` | також `path`, `scheme => https`, `ssl_options`, `username`, `password`, `headers => [{<<"authorization">>, <<"Bearer ..">>}]` |
| `strategy` | `static_round_robin` | той самий вузол, доки він живий; `round_robin` -- по черзі; `random` |
| `retries` | кількість вузлів | скільки вузлів спробувати, якщо немає з'єднання |
| `timeout`, `connect_timeout` | 30000, 5000 | мс |
| `pool_init`, `pool_max`, `pool_queue`, `pool_timeout` | 5, 50, 200, 5000 | пул для кожного вузла; `pool_timeout` -- скільки чекати вільного з'єднання, мс |

Вузол, до якого не вдалося під'єднатись, пропускається 5 секунд. Після `timeout` запит не повторюється: він може ще виконуватись.

Результати
----------

Усі функції повертають `{ok, Response}` (мапа з binary ключами) або

* `{error, {response, HttpStatus, Message, Response}}` -- помилка від Manticore;
* `{error, {connection, Reason}}` -- жоден вузол не відповів, або `timeout`;
* `{error, no_free_connection}` -- усі з'єднання пулу зайняті.

Таблиці і документи
-------------------

```erlang
ok = manticore_table:create(C, products,
  [{title, {text, [indexed, stored]}}, {price, float}, {tags, multi64}, {category_id, integer}],
  [{morphology, stem_en}, {min_infix_len, 2}],
  #{silent => true}).                                             % IF NOT EXISTS

{ok, 1}  = manticore_table:add_document(C, products, #{title => <<"Red ball">>, price => 1.5, tags => [1, 2]}, 1).
{ok, Id} = manticore_table:add_document(C, products, #{title => <<"Blue ball">>, price => 2}).  % id створить Manticore (64 біти)

%% багато документів одним запитом (/bulk)
{ok, _} = manticore_table:replace_documents(C, products, [
  #{id => 3, title => <<"Car">>, price => 9}, #{id => 4, title => <<"Dice">>, price => 1}]).

{ok, Hit} = manticore_table:get_document(C, products, 3).         % або not_found
<<"Car">> = manticore_result:get(title, Hit).

{ok, _} = manticore_table:update_document(C, products, #{price => 10}, 3).                % лише атрибути
{ok, _} = manticore_table:replace_document_part(C, products, #{title => <<"Bus">>}, 3).   % і повнотекстові поля, потрібен Buddy
{ok, _} = manticore_table:delete_document(C, products, 3).
{ok, _} = manticore_table:delete_documents(C, products, manticore_query:range(id, #{gt => 100})).
```

Ще є `drop`, `exists`, `describe`, `status`, `settings`, `show_create`, `truncate`, `optimize`, `flush`, `flush_ramchunk`, `add_column`, `drop_column`, `import`.

Пошук
-----

`manticore_search` -- конструктор запиту, пошук передається останнім аргументом:

```erlang
S = manticore_search:build(manticore_search:new(C, products), [
  {search, <<"ball">>},             % query_string, з операторами повнотекстового пошуку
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

Те саме викликами: `manticore_search:limit(20, manticore_search:search(<<"ball">>, manticore_search:new(C, products)))`.  
`manticore_search:compile(S)` повертає тіло запиту без виконання. Будь-який інший ключ запиту додає `param/3`.

Текст від користувача, у якому не потрібні оператори, екрануйте: `manticore:escape_match(Text)`.

Посторінково (scroll):

```erlang
{ok, P1} = manticore_search:get(manticore_search:option(scroll, true, S)),
Token = manticore_result:scroll(P1),                               % undefined, якщо далі нічого немає
{ok, P2} = manticore_search:get(manticore_search:option(scroll, Token, S)).
```

Нечіткий пошук (Buddy, таблиця з `min_infix_len`): `{option, fuzzy, 1}`.

Векторний і гібридний пошук:

```erlang
{knn, vector_field, 5, 10}                    % схожі на документ з id = 5
{knn, vector_field, [0.1, 0.2, 0.3], 10}      % за вектором
{knn, vector_field, {text, <<"dice game">>}}  % текст, якщо таблиця створена з MODEL_NAME
```

Якщо разом з `knn` є `search`, `match` або `phrase` -- це гібридний пошук (Manticore 25+), результати об'єднуються з `fusion_method = rrf`.

SQL та інше
-----------

```erlang
{ok, Rows} = manticore:sql_rows(C, [<<"SELECT id, price FROM products WHERE MATCH(">>, manticore:quote(Text), <<")">>]).
{ok, Response} = manticore:sql(C, <<"SHOW META">>, raw).

{ok, Rows} = manticore:autocomplete(C, products, <<"bal">>, #{limit => 5}).  % Buddy
{ok, Rows} = manticore:suggest(C, products, <<"bal">>).
{ok, Rows} = manticore:keywords(C, products, <<"red balls">>, #{stats => true}).
```

* `manticore:search/insert/replace/update/delete/bulk/request` -- запити з довільним тілом, як у `Client` з PHP;
* `manticore_pq` -- percolate таблиці, `manticore_nodes` -- статус і змінні сервера, `manticore_cluster` -- реплікація.

Відповідність до PHP
--------------------

| PHP | Erlang |
|---|---|
| `new Client([...])` | `manticore:start/2` |
| `$client->table('t')->addDocument(...)` | `manticore_table:add_document(C, t, ...)` |
| `$client->tables()->status(...)` | `manticore_table:status(C, t)` |
| `new Search($client)`, `->filter()`, `->get()` | `manticore_search:new/2`, `filter`, `get/1` |
| `new BoolQuery()`, `new MatchQuery()`, ... | `manticore_query:must/1`, `match/2`, ... |
| `ResultSet`, `ResultHit` | `manticore_result` |
| `Nodes`, `Cluster`, `Pq` | `manticore_nodes`, `manticore_cluster`, `manticore_pq` |

Тести
-----

`DEPS` -- каталог зі зібраними `jsone`, `cowlib`, `pooler`, наприклад `deps` your_app після `make`:

```sh
make test DEPS=../your_app/deps
make test DEPS=../your_app/deps MANTICORE_TEST=127.0.0.1:9308 # з реальним сервером
```

Без `MANTICORE_TEST` виконуються лише тести, яким не потрібен сервер.  
Кластерні команди (`manticore_cluster`) на реальному кластері не перевірялись.
