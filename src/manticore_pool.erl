-module(manticore_pool).

%% A client is a set of Manticore nodes, every node has own pool of connections (pooler).
%% The node for a request is selected by a strategy, dead nodes are skipped for some time.

-export([
  start/2,
  stop/1,
  request/5,
  config/1
]).

-define(KEY(Name), {manticore, Name}).
-define(DEAD_TIME, 5000). %% ms, do not use a dead node when other nodes are alive


start(Name, Config) when is_atom(Name), is_map(Config) ->
  case persistent_term:get(?KEY(Name), undefined) of
    undefined ->
      {ok, _} = application:ensure_all_started(pooler),
      {ok, _} = application:ensure_all_started(ssl),
      Common = maps:without([hosts], Config),
      Hosts = case maps:get(hosts, Config, []) of
        [] -> [#{}];
        L  -> L
      end,
      Nodes = [ start_node(Name, I, maps:merge(Common, Host)) || {I, Host} <- enumerate(Hosts) ],
      persistent_term:put(?KEY(Name), #{
        nodes    => list_to_tuple(Nodes),
        strategy => maps:get(strategy, Config, static_round_robin),
        retries  => maps:get(retries, Config, length(Nodes)),
        timeout  => maps:get(timeout, Config, 30000),
        pool_timeout => maps:get(pool_timeout, Config, 5000),
        state    => atomics:new(length(Nodes) + 1, [{signed, true}]) %% [current node, dead until ..]
      }),
      {ok, Name};
    _ -> {error, already_started}
  end.

start_node(Name, I, Opts) ->
  Pool = list_to_atom("manticore_" ++ atom_to_list(Name) ++ "_" ++ integer_to_list(I)),
  {ok, _} = pooler:new_pool([
    {name, Pool},
    {init_count, maps:get(pool_init, Opts, 5)},
    {max_count,  maps:get(pool_max, Opts, 50)},
    {queue_max,  maps:get(pool_queue, Opts, 200)},
    {start_mfa,  {manticore_conn, start_link, [Opts]}}
  ]),
  Pool.

stop(Name) ->
  case persistent_term:get(?KEY(Name), undefined) of
    undefined -> {error, not_started};
    #{nodes := Nodes} ->
      persistent_term:erase(?KEY(Name)),
      [ pooler:rm_pool(Pool) || Pool <- tuple_to_list(Nodes) ],
      ok
  end.

config(Name) ->
  case persistent_term:get(?KEY(Name), undefined) of
    undefined -> erlang:error({manticore_client_not_started, Name});
    Config -> Config
  end.


%% {ok, HttpStatus, Body} | {error, {connection, Reason}} | {error, no_free_connection}
request(Name, Method, Path, ContentType, Body) ->
  #{retries := Retries} = Config = config(Name),
  request(Config, {Method, Path, ContentType, Body}, Retries, undefined).

request(_Config, _Request, 0, LastError) -> {error, {connection, LastError}};
request(#{nodes := Nodes, state := St} = Config, {Method, Path, ContentType, Body} = Request, Retries, _LastError) ->
  I = select(Config),
  Pool = element(I, Nodes),
  case pooler:take_member(Pool, maps:get(pool_timeout, Config)) of
    error_no_members -> {error, no_free_connection};
    Pid ->
      Result = try manticore_conn:request(Pid, Method, Path, ContentType, Body, maps:get(timeout, Config))
      catch exit:Reason -> {error, Reason}
      after pooler:return_member(Pool, Pid, ok)
      end,
      case Result of
        {ok, _, _} ->
          atomics:put(St, I + 1, 0),
          Result;
        %% the query may be still executing, so do not send it once more
        {error, timeout} -> {error, {connection, timeout}};
        {error, Reason2} ->
          atomics:put(St, I + 1, now_ms() + ?DEAD_TIME),
          request(Config, Request, Retries - 1, Reason2)
      end
  end.


%% number of the node for the next request
select(#{nodes := Nodes}) when tuple_size(Nodes) =:= 1 -> 1;
select(#{nodes := Nodes, state := St, strategy := Strategy}) ->
  N = tuple_size(Nodes),
  Now = now_ms(),
  Alive = fun(I) -> alive(St, I, Now) end,
  First = case Strategy of
    static_round_robin -> atomics:get(St, 1) rem N;            %% the same node until it is dead
    round_robin        -> (atomics:add_get(St, 1, 1) - 1) rem N; %% next node every time
    random             -> rand:uniform(N) - 1
  end,
  Order = [ (First + K) rem N + 1 || K <- lists:seq(0, N - 1) ],
  case lists:filter(Alive, Order) of
    [I | _] ->
      (Strategy =:= static_round_robin) andalso atomics:put(St, 1, I - 1),
      I;
    [] ->
      %% all nodes are dead: try that one which was marked first
      element(2, lists:min([ {atomics:get(St, I + 1), I} || I <- Order ]))
  end.

alive(St, I, Now) ->
  case atomics:get(St, I + 1) of
    0 -> true;
    Until -> Until =< Now
  end.

now_ms() -> erlang:system_time(millisecond).

enumerate(L) -> lists:zip(lists:seq(1, length(L)), L).
