-module(apns_push).

-export([send_user/2, broadcast_except/2]).

%% APNs provider API requires HTTP/2. Configuration is supplied through
%% application environment; private key material must stay outside Git.
send_user(UserId, Payload) when is_binary(UserId), is_map(Payload) ->
    case application:get_env(imdemo, apns_enabled, false) of
        true ->
            spawn(fun() -> do_send_user(UserId, Payload) end),
            ok;
        _ ->
            ok
    end.

broadcast_except(SenderId, Payload)
        when is_binary(SenderId), is_map(Payload) ->
    case application:get_env(imdemo, apns_enabled, false) of
        true ->
            spawn(fun() -> do_broadcast(SenderId, Payload) end),
            ok;
        _ ->
            ok
    end.

do_broadcast(SenderId, Payload) ->
    case chat_db:list_all_push_tokens() of
        {ok, Tokens} ->
            lists:foreach(
                fun(#{user_id := UserId, token_type := <<"apns">>,
                      push_token := Token})
                        when UserId =/= SenderId ->
                        case send_token(Token, Payload) of
                            ok -> ok;
                            {error, Reason} ->
                                logger:warning("APNs public-group delivery failed: ~p",
                                               [Reason])
                        end;
                   (_) -> ok
                end, Tokens);
        {error, Reason} ->
            logger:warning("Unable to load APNs public-group tokens: ~p", [Reason])
    end.

do_send_user(UserId, Payload) ->
    case chat_db:list_push_tokens(UserId) of
        {ok, Tokens} ->
            lists:foreach(
                fun(#{token_type := <<"apns">>, push_token := Token}) ->
                        case send_token(Token, Payload) of
                            ok -> ok;
                            {error, Reason} ->
                                logger:warning("APNs delivery failed: ~p", [Reason])
                        end;
                   (_) -> ok
                end, Tokens);
        {error, Reason} ->
            logger:warning("Unable to load APNs tokens: ~p", [Reason])
    end.

send_token(DeviceToken, Payload) ->
    try
        TeamId = required_env(apns_team_id),
        KeyId = required_env(apns_key_id),
        Topic = required_env(apns_bundle_id),
        KeyFile = required_env(apns_key_file),
        Host = case application:get_env(imdemo, apns_environment, production) of
            sandbox -> "api.sandbox.push.apple.com";
            _ -> "api.push.apple.com"
        end,
        Now = erlang:system_time(second),
        Jwk = jose_jwk:from_pem_file(binary_to_list(KeyFile)),
        Signed = jose_jwt:sign(
            Jwk,
            #{<<"alg">> => <<"ES256">>, <<"kid">> => KeyId},
            #{<<"iss">> => TeamId, <<"iat">> => Now}
        ),
        {_Alg, Compact} = jose_jws:compact(Signed),
        Body = jsx:encode(notification_payload(Payload)),
        Headers = [
            {<<"authorization">>, <<"bearer ", Compact/binary>>},
            {<<"apns-topic">>, Topic},
            {<<"apns-push-type">>, <<"alert">>},
            {<<"apns-priority">>, <<"10">>},
            {<<"content-type">>, <<"application/json">>}
        ],
        send_http2(Host, DeviceToken, Headers, Body)
    catch
        Class:Reason ->
            {error, {Class, Reason}}
    end.

send_http2(Host, DeviceToken, Headers, Body) ->
    Path = <<"/3/device/", DeviceToken/binary>>,
    Opts = #{
        transport => tls,
        protocols => [http2],
        tls_opts => [
            {verify, verify_peer},
            {cacerts, public_key:cacerts_get()}
        ]
    },
    case gun:open(Host, 443, Opts) of
        {ok, ConnPid} ->
            try
                case gun:await_up(ConnPid, 8000) of
                    {ok, http2} ->
                        StreamRef = gun:post(ConnPid, Path, Headers, Body),
                        case gun:await(ConnPid, StreamRef, 8000) of
                            {response, fin, Status, _RespHeaders}
                                    when Status >= 200, Status < 300 ->
                                ok;
                            {response, nofin, Status, _RespHeaders} ->
                                case gun:await(ConnPid, StreamRef, 8000) of
                                    {data, fin, _RespBody} when Status >= 200,
                                                               Status < 300 -> ok;
                                    {data, fin, RespBody} ->
                                        {error, {apns_http, Status, RespBody}};
                                    Other -> {error, {apns_response, Status, Other}}
                                end;
                            {response, fin, Status, _} ->
                                {error, {apns_http_status, Status}};
                            Other ->
                                {error, {apns_response, Other}}
                        end;
                    Other ->
                        {error, {apns_connection, Other}}
                end
            after
                try gun:close(ConnPid)
                catch
                    _:_ -> ok
                end
            end;
        {error, Reason} ->
            {error, {apns_connect, Reason}}
    end.

notification_payload(Payload) ->
    From = maps:get(<<"from">>, Payload, <<"新消息">>),
    Room = maps:get(<<"room">>, Payload, <<"direct">>),
    GroupId = maps:get(<<"group_id">>, Payload, <<>>),
    Message = maps:get(<<"message">>, Payload, <<"你收到一条新消息">>),
    Title = case Room of
        <<"private_group">> -> <<"群聊消息">>;
        <<"group">> -> <<"公共群聊消息">>;
        _ -> <<From/binary, " 发来消息">>
    end,
    Body = case Room of
        <<"private_group">> -> <<GroupId/binary, ": ", Message/binary>>;
        _ -> Message
    end,
    #{<<"aps">> => #{
        <<"alert">> => #{<<"title">> => Title, <<"body">> => Body},
        <<"sound">> => <<"default">>,
        <<"badge">> => 1
    },
      <<"groupim">> => #{
          <<"room">> => Room,
          <<"peer_id">> => From,
          <<"group_id">> => GroupId
      }}.

required_env(Key) ->
    case application:get_env(imdemo, Key) of
        {ok, Value} when is_binary(Value), byte_size(Value) > 0 -> Value;
        {ok, Value} when is_list(Value), Value =/= [] -> list_to_binary(Value);
        _ -> error({missing_apns_configuration, Key})
    end.
