-module(manticore_conn).

%% One persistent (keep-alive) HTTP/1.1 connection to Manticore, a member of the pooler pool.
%% It connects on the first request, so the application can be started before Manticore.

-behaviour(gen_server).

-export([
  start_link/1,
  request/6
]).

-export([
  init/1,
  handle_call/3,
  handle_cast/2,
  handle_info/2,
  terminate/2
]).

-record(state, {opts, mod, socket}).

-define(MAX_HEADERS_SIZE, 65536).


start_link(Opts) ->
  gen_server:start_link(?MODULE, Opts, []).


%% returns {ok, HttpStatus, Body} | {error, Reason}
request(Pid, Method, Path, ContentType, Body, Timeout) ->
  %% the server process checks Timeout for every socket operation by itself
  gen_server:call(Pid, {request, Method, Path, ContentType, Body, Timeout}, infinity).


init(Opts) ->
  Mod = case maps:get(scheme, Opts, http) of
    https -> ssl;
    http  -> gen_tcp
  end,
  {ok, #state{opts = Opts, mod = Mod}}.


handle_call({request, Method, Path, ContentType, Body, Timeout}, _From, #state{opts = Opts} = State) ->
  Request = encode_request(Method, Path, ContentType, Body, Opts),
  Deadline = now_ms() + Timeout,
  {Reply, State2} = do_request(Request, Deadline, State),
  {reply, Reply, State2};
handle_call(_, _From, State) ->
  {reply, {error, unknown_call}, State}.

handle_cast(_, State) -> {noreply, State}.
handle_info(_, State) -> {noreply, State}.
terminate(_Reason, State) -> disconnect(State), ok.


do_request(Request, Deadline, #state{socket = undefined} = State) ->
  case connect(State) of
    {ok, State2} ->
      case exchange(Request, Deadline, State2) of
        {{error, {stale, Reason}}, State3} -> {{error, Reason}, State3};
        Result -> Result
      end;
    {error, Reason} -> {{error, Reason}, State}
  end;
do_request(Request, Deadline, State) ->
  case exchange(Request, Deadline, State) of
    %% the server has closed an idle connection and did not answer anything: use a new one
    {{error, {stale, _}}, State2} -> do_request(Request, Deadline, State2);
    Result -> Result
  end.


exchange(Request, Deadline, #state{mod = Mod, socket = Socket} = State) ->
  case Mod:send(Socket, Request) of
    ok ->
      case read_headers(<<>>, Deadline, State) of
        {ok, Status, Headers, Rest} ->
          case read_body(Status, Headers, Rest, Deadline, State) of
            {ok, Body, KeepAlive} ->
              State2 = case KeepAlive of
                true  -> State;
                false -> disconnect(State)
              end,
              {{ok, Status, Body}, State2};
            {error, Reason} -> {{error, Reason}, disconnect(State)}
          end;
        {error, Reason} -> {{error, Reason}, disconnect(State)}
      end;
    {error, Reason} -> {{error, {stale, Reason}}, disconnect(State)}
  end.


connect(#state{opts = Opts, mod = Mod} = State) ->
  Host = to_list(maps:get(host, Opts, "127.0.0.1")),
  Port = maps:get(port, Opts, 9308),
  TcpOpts = [binary, {active, false}, {nodelay, true}, {packet, raw}, {send_timeout, 30000}, {send_timeout_close, true}],
  SslOpts = case Mod of
    ssl -> maps:get(ssl_options, Opts, ssl_options(Host));
    _   -> []
  end,
  case Mod:connect(Host, Port, TcpOpts ++ SslOpts, maps:get(connect_timeout, Opts, 5000)) of
    {ok, Socket}    -> {ok, State#state{socket = Socket}};
    {error, Reason} -> {error, Reason}
  end.

ssl_options(Host) ->
  [{verify, verify_peer},
   {cacerts, public_key:cacerts_get()},
   {server_name_indication, Host},
   {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}].

disconnect(#state{socket = undefined} = State) -> State;
disconnect(#state{mod = Mod, socket = Socket} = State) ->
  catch Mod:close(Socket),
  State#state{socket = undefined}.


encode_request(Method, Path, ContentType, Body, Opts) ->
  Headers = [
    {<<"host">>, [to_list(maps:get(host, Opts, "127.0.0.1")), ":", integer_to_list(maps:get(port, Opts, 9308))]},
    {<<"connection">>, <<"keep-alive">>},
    {<<"content-type">>, ContentType},
    {<<"content-length">>, integer_to_binary(iolist_size(Body))}
  ] ++ auth(Opts) ++ maps:get(headers, Opts, []),
  [Method, " ", maps:get(path, Opts, ""), Path, " HTTP/1.1\r\n",
   [[Name, ": ", Value, "\r\n"] || {Name, Value} <- Headers], "\r\n", Body].

auth(#{username := User, password := Pass}) when User =/= undefined, Pass =/= undefined ->
  [{<<"authorization">>, [<<"Basic ">>, base64:encode(iolist_to_binary([User, ":", Pass]))]}];
auth(_) -> [].


read_headers(Acc, Deadline, State) ->
  case binary:match(Acc, <<"\r\n\r\n">>) of
    nomatch when byte_size(Acc) > ?MAX_HEADERS_SIZE -> {error, too_big_headers};
    nomatch ->
      case recv(0, Deadline, State) of
        {ok, Data} -> read_headers(<<Acc/binary, Data/binary>>, Deadline, State);
        {error, closed} when Acc =:= <<>> -> {error, {stale, closed}};
        {error, Reason} -> {error, Reason}
      end;
    _ ->
      try
        {_Version, Status, _Text, Rest} = cow_http:parse_status_line(Acc),
        {Headers, Rest2} = cow_http:parse_headers(Rest),
        case Status of
          100 -> read_headers(Rest2, Deadline, State); %% 100 Continue
          _   -> {ok, Status, Headers, Rest2}
        end
      catch _:_ -> {error, bad_http_response}
      end
  end.


read_body(Status, _, _, _, _) when Status =:= 204; Status =:= 304 -> {ok, <<>>, true};
read_body(_Status, Headers, Rest, Deadline, State) ->
  KeepAlive = string:lowercase(header(<<"connection">>, Headers, <<"keep-alive">>)) =/= <<"close">>,
  case {string:lowercase(header(<<"transfer-encoding">>, Headers, <<>>)), header(<<"content-length">>, Headers, undefined)} of
    {<<"chunked">>, _} ->
      read_chunked(Rest, {0, 0}, [], KeepAlive, Deadline, State);
    {_, undefined} ->
      read_until_close([Rest], Deadline, State);
    {_, Length} ->
      case binary_to_integer(Length) - byte_size(Rest) of
        0 -> {ok, Rest, KeepAlive};
        N when N > 0 ->
          case recv(N, Deadline, State) of
            {ok, Data} -> {ok, <<Rest/binary, Data/binary>>, KeepAlive};
            {error, Reason} -> {error, Reason}
          end;
        N -> {ok, binary:part(Rest, 0, byte_size(Rest) + N), false}
      end
  end.

read_chunked(Data, TeState, Acc, KeepAlive, Deadline, State) ->
  case cow_http_te:stream_chunked(Data, TeState) of
    more -> read_more_chunks(Data, TeState, Acc, KeepAlive, Deadline, State);
    {more, Chunk, TeState2} -> read_more_chunks(<<>>, TeState2, [Chunk | Acc], KeepAlive, Deadline, State);
    {more, Chunk, Rest, TeState2} when is_binary(Rest) ->
      read_more_chunks(Rest, TeState2, [Chunk | Acc], KeepAlive, Deadline, State);
    {more, Chunk, _Length, TeState2} -> read_more_chunks(<<>>, TeState2, [Chunk | Acc], KeepAlive, Deadline, State);
    %% do not reuse the connection when something is left after the last chunk
    {done, Trailers, Rest} when is_atom(Trailers) ->
      {ok, iolist_to_binary(lists:reverse(Acc)), KeepAlive andalso {Trailers, Rest} =:= {no_trailers, <<>>}};
    {done, Chunk, Trailers, Rest} ->
      {ok, iolist_to_binary(lists:reverse([Chunk | Acc])), KeepAlive andalso {Trailers, Rest} =:= {no_trailers, <<>>}}
  end.

read_more_chunks(Buffer, TeState, Acc, KeepAlive, Deadline, State) ->
  case recv(0, Deadline, State) of
    {ok, Data} -> read_chunked(<<Buffer/binary, Data/binary>>, TeState, Acc, KeepAlive, Deadline, State);
    {error, Reason} -> {error, Reason}
  end.

read_until_close(Acc, Deadline, State) ->
  case recv(0, Deadline, State) of
    {ok, Data} -> read_until_close([Data | Acc], Deadline, State);
    {error, closed} -> {ok, iolist_to_binary(lists:reverse(Acc)), false};
    {error, Reason} -> {error, Reason}
  end.


recv(Length, Deadline, #state{mod = Mod, socket = Socket}) ->
  case Deadline - now_ms() of
    Left when Left > 0 -> Mod:recv(Socket, Length, Left);
    _ -> {error, timeout}
  end.

header(Name, Headers, Default) ->
  case lists:keyfind(Name, 1, Headers) of
    {_, Value} -> Value;
    false -> Default
  end.

now_ms() -> erlang:monotonic_time(millisecond).

to_list(X) when is_binary(X) -> binary_to_list(X);
to_list(X) when is_atom(X) -> atom_to_list(X);
to_list(X) -> X.
