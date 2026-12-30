-module(push_handler).
-behaviour(cowboy_websocket).

-export([init/2, websocket_init/1, websocket_handle/2,
         websocket_info/2, terminate/3]).

init(Req0, _State) ->
    case http_cors:allowed(Req0) of
        true ->
            {cowboy_websocket, Req0, #{authenticated => false},
             #{idle_timeout => 60000, max_frame_size => 16384}};
        false ->
            Req = cowboy_req:reply(403,
                #{<<"content-type">> => <<"text/plain">>},
                <<"Forbidden">>, Req0),
            {ok, Req, undefined}
    end.

websocket_init(State) ->
    {ok, State}.

websocket_handle({text, Msg}, #{authenticated := false} = State) ->
    try jsx:decode(Msg, [return_maps]) of
        #{<<"type">> := <<"auth">>, <<"token">> := Token,
          <<"device_id">> := DeviceId}
                when is_binary(Token), byte_size(Token) > 0,
                     is_binary(DeviceId), byte_size(DeviceId) >= 8,
                     byte_size(DeviceId) =< 128 ->
            authenticate(Token, DeviceId, State);
        _ ->
            send_error(<<"认证消息格式无效">>, State)
    catch _:_ ->
        send_error(<<"认证消息格式错误">>, State)
    end;

websocket_handle({text, Msg},
                 #{authenticated := true, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, _UserId} ->
            try jsx:decode(Msg, [return_maps]) of
                #{<<"type">> := <<"ping">>} ->
                    send_json(#{<<"type">> => <<"pong">>,
                                <<"ts">> => erlang:system_time(millisecond)}, State);
                _ ->
                    send_error(<<"推送通道只接受心跳消息">>, State)
            catch _:_ ->
                send_error(<<"消息格式错误">>, State)
            end;
        _ ->
            {stop, State}
    end;
websocket_handle(_Frame, State) ->
    {ok, State}.

authenticate(Token, DeviceId, State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            case chat_db:register_device(UserId, DeviceId) of
                ok ->
                    push_registry:register(UserId, DeviceId, self()),
                    Welcome = #{<<"type">> => <<"push_ready">>,
                                <<"user_id">> => UserId,
                                <<"device_id">> => DeviceId},
                    {reply, {text, jsx:encode(Welcome)},
                     State#{authenticated => true, token => Token,
                            user_id => UserId, device_id => DeviceId}};
                _ ->
                    send_error(<<"设备注册失败">>, State)
            end;
        _ ->
            send_error(<<"Token 无效或已过期">>, State)
    end.

websocket_info({push_send, Payload},
               #{authenticated := true, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, _UserId} -> send_json(Payload, State);
        _ -> {stop, State}
    end;
websocket_info(_Info, State) ->
    {ok, State}.

terminate(_Reason, _Req,
          #{authenticated := true, user_id := UserId,
            device_id := DeviceId}) ->
    push_registry:unregister(UserId, DeviceId, self()),
    ok;
terminate(_Reason, _Req, _State) ->
    ok.

send_json(Data, State) ->
    {reply, {text, jsx:encode(Data)}, State}.

send_error(Message, State) ->
    send_json(#{<<"type">> => <<"error">>, <<"msg">> => Message}, State).
