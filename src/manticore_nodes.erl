-module(manticore_nodes).

%% Server commands

-export([
  status/1, status/2,
  variables/1, variables/2,
  set/3,
  tables/1, tables/2,
  threads/1,
  agent_status/1,
  plugins/1,
  reload_plugins/2,
  reload_tables/1,
  create_function/4,
  drop_function/2,
  create_plugin/4,
  drop_plugin/3,
  flush_attributes/1,
  flush_hostnames/1,
  flush_logs/1
]).


status(C) -> manticore:sql_rows(C, <<"SHOW STATUS">>).
status(C, Pattern) -> manticore:sql_rows(C, [<<"SHOW STATUS LIKE ">>, manticore:quote(Pattern)]).

variables(C) -> manticore:sql_rows(C, <<"SHOW VARIABLES">>).
variables(C, Pattern) -> manticore:sql_rows(C, [<<"SHOW VARIABLES LIKE ">>, manticore:quote(Pattern)]).

%% SET GLOBAL
set(C, Name, Value) when is_integer(Value); is_float(Value) ->
  run(C, [<<"SET GLOBAL ">>, b(Name), <<"=">>, b(Value)]);
set(C, Name, Value) -> run(C, [<<"SET GLOBAL ">>, b(Name), <<"=">>, manticore:quote(Value)]).

tables(C) -> manticore:sql_rows(C, <<"SHOW TABLES">>).
tables(C, Pattern) -> manticore:sql_rows(C, [<<"SHOW TABLES LIKE ">>, manticore:quote(Pattern)]).

threads(C) -> manticore:sql_rows(C, <<"SHOW THREADS">>).
agent_status(C) -> manticore:sql_rows(C, <<"SHOW AGENT STATUS">>).
plugins(C) -> manticore:sql_rows(C, <<"SHOW PLUGINS">>).
reload_plugins(C, Library) -> run(C, [<<"RELOAD PLUGINS FROM SONAME ">>, manticore:quote(Library)]).
reload_tables(C) -> run(C, <<"RELOAD TABLES">>).

%% Type: int | bigint | float | string
create_function(C, Name, Type, Library) ->
  run(C, [<<"CREATE FUNCTION ">>, b(Name), <<" RETURNS ">>, b(Type), <<" SONAME ">>, manticore:quote(Library)]).
drop_function(C, Name) -> run(C, [<<"DROP FUNCTION ">>, b(Name)]).
create_plugin(C, Name, Type, Library) ->
  run(C, [<<"CREATE PLUGIN ">>, b(Name), <<" TYPE ">>, manticore:quote(Type), <<" SONAME ">>, manticore:quote(Library)]).
drop_plugin(C, Name, Type) -> run(C, [<<"DROP PLUGIN ">>, b(Name), <<" TYPE ">>, manticore:quote(Type)]).

flush_attributes(C) -> run(C, <<"FLUSH ATTRIBUTES">>).
flush_hostnames(C) -> run(C, <<"FLUSH HOSTNAMES">>).
flush_logs(C) -> run(C, <<"FLUSH LOGS">>).


run(C, Sql) ->
  case manticore:sql(C, Sql, raw) of
    {ok, _} -> ok;
    Error -> Error
  end.

b(X) -> manticore:to_bin(X).
