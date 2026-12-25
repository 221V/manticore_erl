-module(manticore_cluster).

%% Replication clusters

-export([
  create/2, create/3,
  join/3,
  delete/2,
  add_table/3,
  drop_table/3,
  update_nodes/2,
  set/4
]).


%% Opts: #{path => "/var/data/c1", nodes => "10.0.0.1:9312,10.0.0.2:9312"}
create(C, Cluster) -> create(C, Cluster, #{}).
create(C, Cluster, Opts) -> run(C, [<<"CREATE CLUSTER ">>, b(Cluster), options(Opts)]).

%% #{at => "10.0.0.1:9312"} | #{path => .., nodes => ..}
join(C, Cluster, #{at := Node}) -> run(C, [<<"JOIN CLUSTER ">>, b(Cluster), <<" AT ">>, manticore:quote(Node)]);
join(C, Cluster, Opts) -> run(C, [<<"JOIN CLUSTER ">>, b(Cluster), options(Opts)]).

delete(C, Cluster) -> run(C, [<<"DELETE CLUSTER ">>, b(Cluster)]).
add_table(C, Cluster, Table) -> run(C, [<<"ALTER CLUSTER ">>, b(Cluster), <<" ADD ">>, b(Table)]).
drop_table(C, Cluster, Table) -> run(C, [<<"ALTER CLUSTER ">>, b(Cluster), <<" DROP ">>, b(Table)]).
update_nodes(C, Cluster) -> run(C, [<<"ALTER CLUSTER ">>, b(Cluster), <<" UPDATE nodes">>]).

set(C, Cluster, Name, Value) ->
  V = case Value of
    _ when is_integer(Value) -> b(Value);
    _ -> manticore:quote(Value)
  end,
  run(C, [<<"SET CLUSTER ">>, b(Cluster), <<" GLOBAL ">>, manticore:quote(Name), <<" = ">>, V]).


options(Opts) ->
  case [ [manticore:quote(V), <<" AS ">>, b(K)] || {K, V} <- maps:to_list(Opts) ] of
    [] -> <<>>;
    L  -> [<<" ">>, lists:join(<<", ">>, L)]
  end.

run(C, Sql) ->
  case manticore:sql(C, Sql, raw) of
    {ok, _} -> ok;
    Error -> Error
  end.

b(X) -> manticore:to_bin(X).
