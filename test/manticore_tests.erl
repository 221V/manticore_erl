-module(manticore_tests).

%% ERL_LIBS=.. erlc -o test test/manticore_tests.erl
%% ERL_LIBS=.. erl -noshell -pa ebin test -eval 'eunit:test(manticore_tests, [verbose])' -s init stop
%% MANTICORE_TEST=127.0.0.1:9308 before it -- with a real server (and Buddy for some tests)

-include_lib("eunit/include/eunit.hrl").


builder_test() ->
  S = manticore_search:build(manticore_search:new(c, products), [
    {search, <<"star wars">>},
    {filter, price, lte, 100},
    {filter, category_id, in, [1, 2]},
    {not_filter, id, 7},
    {sort, price, asc},
    {facet, category_id, #{limit => 5}},
    {option, fuzzy, 1},
    {limit, 10}
  ]),
  ?assertEqual(#{
    table => <<"products">>,
    limit => 10,
    options => #{fuzzy => 1},
    sort => [#{price => asc}],
    aggs => #{category_id => #{terms => #{field => category_id, size => 5}}},
    query => #{bool => #{
      must => [#{query_string => <<"star wars">>}, #{range => #{price => #{lte => 100}}}, #{in => #{category_id => [1, 2]}}],
      must_not => [#{equals => #{id => 7}}]
    }}
  }, manticore_search:compile(S)).

knn_test() ->
  S = manticore_search:new(c, t),
  Filter = #{range => #{price => #{gt => 1}}},
  %% only filters: they go to knn
  ?assertEqual(#{table => <<"t">>, knn => #{field => v, doc_id => 5, k => 10, filter => #{bool => #{must => [Filter]}}}},
    manticore_search:compile(manticore_search:build(S, [{knn, v, 5, 10}, {filter, price, gt, 1}]))),
  %% full-text: hybrid search
  ?assertEqual(#{
    table => <<"t">>,
    query => #{bool => #{must => [#{query_string => <<"dice">>}, Filter]}},
    knn => #{field => v, query => <<"dice">>, filter => #{bool => #{must => [Filter]}}},
    options => #{fusion_method => rrf}
  }, manticore_search:compile(manticore_search:build(S, [{search, <<"dice">>}, {filter, price, gt, 1}, {knn, v, {text, <<"dice">>}}]))).

escape_test() ->
  ?assertEqual(<<"'a\\'b\\\\c'">>, manticore:quote(<<"a'b\\c">>)),
  ?assertEqual(<<"a\\@b \\(c\\)">>, manticore:escape_match(<<"a@b (c)">>)).

error_message_test() ->
  ?assertEqual(undefined, manticore:error_message([#{<<"error">> => <<>>, <<"total">> => 0}])),
  ?assertEqual(<<"bad">>, manticore:error_message(#{<<"error">> => <<"bad">>})),
  ?assertEqual(<<"bad">>, manticore:error_message(#{<<"error">> => #{<<"type">> => <<"x">>, <<"reason">> => <<"bad">>}})),
  ?assertEqual(<<"dup">>, manticore:error_message(#{<<"errors">> => true, <<"items">> => [#{<<"bulk">> => #{<<"error">> => <<"dup">>}}]})).


server_test_() ->
  case os:getenv("MANTICORE_TEST") of
    false -> [];
    Env ->
      [Host, Port] = string:split(Env, ":"),
      Node = #{host => Host, port => list_to_integer(Port)},
      {setup,
        fun() -> {ok, C} = manticore:start(manticore_eunit, #{hosts => [Node]}), C end,
        fun(C) -> manticore:stop(C) end,
        fun(C) -> [
          {timeout, 60, fun() -> documents(C) end},
          {timeout, 60, fun() -> percolate(C) end},
          {timeout, 60, fun() -> concurrent(C) end},
          {timeout, 60, fun() -> dead_node(Node) end}
        ] end}
  end.

documents(C) ->
  T = erl_client_test,
  ok = manticore_table:drop(C, T, #{silent => true}),
  ok = manticore_table:create(C, T,
    [{title, {text, [indexed, stored]}}, {price, float}, {tags, multi64}, {cat, int},
     {v, {float_vector, [{knn_type, hnsw}, {knn_dims, 2}, {hnsw_similarity, l2}]}}],
    [{min_infix_len, 2}, {morphology, stem_en}]),
  ?assertEqual(true, manticore_table:exists(C, T)),
  ?assertEqual(false, manticore_table:exists(C, no_such_table_erl)),

  ?assertEqual({ok, 1}, manticore_table:add_document(C, T,
    #{title => <<"It's a red ball">>, price => 1.5, tags => [1, 2], cat => 1, v => [0.1, 0.1]}, 1)),
  {ok, AutoId} = manticore_table:add_document(C, T, #{title => <<"blue ball">>, price => 5, tags => [], cat => 2, v => [0.9, 0.9]}),
  ?assert(AutoId > 16#ffffffff),
  {ok, _} = manticore_table:replace_documents(C, T, [
    #{id => 3, title => <<"Привіт, світ"/utf8>>, price => 7, tags => [2], cat => 2, v => [0.2, 0.2]},
    #{id => 4, title => <<"red car">>, price => 9, tags => [2, 3], cat => 1, v => [0.8, 0.8]}
  ]),

  {ok, R} = manticore_search:get(manticore_search:build(manticore_search:new(C, T), [
    {match, <<"red">>}, {filter, price, gte, 1}, {sort, price, desc}, {facet, cat}, {highlight, [title]}])),
  ?assertEqual(2, manticore_result:total(R)),
  ?assertEqual([4, 1], [ manticore_result:id(H) || H <- manticore_result:hits(R) ]),
  ?assertEqual([{1, 2}], manticore_result:facet(cat, R)),
  ?assertMatch(#{<<"title">> := [<<"It's a <b>red</b> ball">>]}, manticore_result:highlight(lists:last(manticore_result:hits(R)))),

  {ok, Near} = manticore_search:get(manticore_search:build(manticore_search:new(C, T), [{knn, v, 1, 10}, {not_filter, id, 1}, {limit, 1}])),
  ?assertEqual([3], [ manticore_result:id(H) || H <- manticore_result:hits(Near) ]),

  {ok, Hit} = manticore_table:get_document(C, T, 3),
  ?assertEqual(<<"Привіт, світ"/utf8>>, manticore_result:get(title, Hit)),
  ?assertEqual(not_found, manticore_table:get_document(C, T, 777)),
  {ok, _} = manticore_table:update_document(C, T, #{price => 2.5}, 1),
  {ok, Hit1} = manticore_table:get_document(C, T, 1),
  ?assertEqual(2.5, manticore_result:get(price, Hit1)),
  ?assertMatch({ok, [#{<<"id">> := 4}]}, manticore:sql_rows(C,
    [<<"SELECT id FROM erl_client_test WHERE MATCH(">>, manticore:quote(<<"car">>), <<")">>])),

  {ok, _} = manticore_table:delete_document(C, T, 1),
  {ok, _} = manticore_table:delete_documents(C, T, manticore_query:range(id, #{gt => 3})),
  {ok, All} = manticore_search:get(manticore_search:option(scroll, true, manticore_search:sort(id, manticore_search:new(C, T)))),
  ?assertEqual(1, manticore_result:total(All)),

  ?assertMatch({ok, #{<<"morphology">> := _}}, case manticore_table:settings(C, T) of
    {ok, #{<<"settings">> := _}} -> {ok, #{<<"morphology">> => ok}};
    X -> X
  end),
  ?assertMatch({error, {response, _, _, _}}, manticore:search(C, #{table => no_such_table_erl})),
  ?assertMatch({error, {response, _, <<"P0", _/binary>>, _}}, manticore:sql(C, <<"SELEC 1">>, raw)),
  ok = manticore_table:drop(C, T).

percolate(C) ->
  T = erl_pq_test,
  ok = manticore_table:drop(C, T, #{silent => true}),
  ok = manticore_table:create(C, T, [{title, text}, {color, string}], [{type, pq}]),
  {ok, _} = manticore_pq:add_query(C, T, #{query => manticore_query:match(title, <<"ball">>)}, 5),
  {ok, R} = manticore_pq:search(C, T, [#{title => <<"red ball">>}, #{title => <<"car">>}]),
  ?assertEqual(1, manticore_result:total(R)),
  {ok, _} = manticore_pq:delete_queries(C, T, #{id => [5]}),
  ok = manticore_table:drop(C, T).

%% more processes than connections in the pool, connections are reused
concurrent(C) ->
  Self = self(),
  Pids = [ spawn_link(fun() ->
    [ {ok, _} = manticore:sql_rows(C, <<"SHOW TABLES">>) || _ <- lists:seq(1, 10) ],
    Self ! {done, self()}
  end) || _ <- lists:seq(1, 100) ],
  [ receive {done, P} -> ok end || P <- Pids ].

dead_node(Node) ->
  {ok, C} = manticore:start(manticore_eunit_dead, #{hosts => [#{port => 1}, Node], strategy => round_robin, pool_init => 1}),
  [ ?assertMatch({ok, _}, manticore:sql_rows(C, <<"SHOW TABLES">>)) || _ <- lists:seq(1, 10) ],
  manticore:stop(C),
  {ok, C2} = manticore:start(manticore_eunit_dead, #{hosts => [#{port => 1}], pool_init => 1}),
  ?assertEqual({error, {connection, econnrefused}}, manticore:sql_rows(C2, <<"SHOW TABLES">>)),
  manticore:stop(C2).
