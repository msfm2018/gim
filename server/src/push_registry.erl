-module(push_registry).

-export([register/3, unregister/3, is_online/1, send_to/2]).

%% Push sockets are deliberately isolated from chat_registry. They must never
%% affect account online presence or WebRTC session ownership.

register(UserId, DeviceId, Pid)
        when is_binary(UserId), is_binary(DeviceId), is_pid(Pid) ->
    ok = pg:join({groupim_push_user, UserId}, Pid),
    ok = pg:join({groupim_push_device, UserId, DeviceId}, Pid),
    ok.

unregister(UserId, DeviceId, Pid)
        when is_binary(UserId), is_binary(DeviceId), is_pid(Pid) ->
    _ = try pg:leave({groupim_push_user, UserId}, Pid)
        catch
            _:_ -> ok
        end,
    _ = try pg:leave({groupim_push_device, UserId, DeviceId}, Pid)
        catch
            _:_ -> ok
        end,
    ok.

is_online(UserId) when is_binary(UserId) ->
    members({groupim_push_user, UserId}) =/= [].

send_to(UserId, Payload) when is_binary(UserId), is_map(Payload) ->
    Pids = members({groupim_push_user, UserId}),
    lists:foreach(fun(Pid) -> Pid ! {push_send, Payload} end, Pids),
    Pids =/= [].

members(Group) ->
    try pg:get_members(Group)
    catch _:_ -> []
    end.
