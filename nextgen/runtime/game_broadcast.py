"""Send the existing Funcom broadcast protocol to the owned game broker."""
import base64
import json
import re
import subprocess
import time
from datetime import datetime, timezone
from uuid import uuid4

import world


def publish(broker, kind, request):
    if not isinstance(request, dict):
        raise ValueError("Broadcast data is required.")
    if kind == "generic":
        title, body, duration = request.get("title"), request.get("body"), request.get("durationSec")
        if (not isinstance(title, str) or not title.strip() or len(title) > 256
                or not isinstance(body, str) or len(body) > 4096
                or type(duration) is not int or not 1 <= duration <= 3600):
            raise ValueError("Enter a broadcast title, message, and duration from 1 to 3600 seconds.")
        payload = {"BroadcastDuration": duration, "LocalizedText": [
            {"Key": locale, "Title": title, "Body": body} for locale in ("en", "en-US")
        ]}
        broadcast_type = "Generic"
        message = "Broadcast queued on the game broker."
    else:
        reason, delay, frequency, duration, cancel = (request.get(key) for key in
            ("shutdownType", "delayMinutes", "frequency", "duration", "cancel"))
        if (reason not in ("Restart", "Shutdown", "Maintenance", "Update") or type(cancel) is not bool
                or type(delay) is not int or not 0 <= delay <= 1440
                or type(frequency) is not int or not 0 <= frequency <= 86400
                or type(duration) is not int or not 0 <= duration <= 86400):
            raise ValueError("Enter a valid shutdown countdown.")
        timestamp = int(time.time()) + delay * 60
        payload = {"ShutdownType": reason, "ShouldCancel": cancel, "ShutdownTimestamp": timestamp,
                   "BroadcastFrequency": frequency, "ShutdownDuration": duration, "DateTimestamp": timestamp}
        broadcast_type = "ServerShutdown"
        message = "Countdown cancellation queued." if cancel else "Countdown queued on the game broker."
    send_server_command(broker, {"ServerCommand": "ServiceBroadcast", "BroadcastType": broadcast_type,
                                 "BroadcastPayload": payload})
    return {"ok": True, "message": message}


def command_auth(broker):
    if not broker.endswith("-rmq-game"):
        raise ValueError("Server commands require the selected world's game broker.")
    container = world.owned("container", broker)
    if not container or not container["State"]["Running"]:
        raise ValueError("Start the battlegroup before sending a server command.")
    key_file = world.PRIVATE / "server-commands.auth"
    if not key_file.is_file():
        raise ValueError("Restart the battlegroup to enable NextGen live commands.")
    return key_file.read_text(encoding="ascii").strip()


def encode_command(auth, command):
    inner = json.dumps(command, ensure_ascii=False, separators=(",", ":"))
    envelope = json.dumps({"Version": 2, "AuthToken": auth, "MessageContent": inner},
                          ensure_ascii=False, separators=(",", ":"))
    return base64.b64encode(envelope.encode()).decode("ascii")


def send_server_command(broker, command):
    encoded = encode_command(command_auth(broker), command)
    erlang = f"""
XName = rabbit_misc:r(<<"/">>, exchange, <<"heartbeats">>),
X = rabbit_exchange:lookup_or_die(XName),
P = {{list_to_atom("P_basic"), <<"Content">>, undefined, [], undefined, undefined, undefined,
      undefined, undefined, <<"dst-{uuid4().hex}">>, undefined, undefined, <<"fls">>, <<"fls_backend">>, undefined}},
Content = rabbit_basic:build_content(P, base64:decode(<<"{encoded}">>)),
{{ok, Msg}} = rabbit_basic:message(XName, <<"notifications">>, Content),
[_ | _] = rabbit_exchange:route(X, Msg, #{{return_binding_keys => true}}),
ok = rabbit_queue_type:publish_at_most_once(X, Msg),
{{ok,enqueued}}.
"""
    output = world.podman("exec", "--user", "100:101", broker, "/opt/rabbitmq/sbin/rabbitmqctl",
                         "eval", erlang, capture=True).stdout
    if "{ok,enqueued}" not in "".join(output.split()):
        raise ValueError("The game broker did not confirm the server command.")


def send_whisper(broker, target, body, sender, impersonated):
    if not broker.endswith("-rmq-game"):
        raise ValueError("Whispers require the selected world's game broker.")
    container = world.owned("container", broker)
    if not container or not container["State"]["Running"]:
        raise ValueError("Start the battlegroup before sending a whisper.")
    content = {"Id": str(time.time_ns()), "ChannelType": "ETextChatChannelType::Whispers",
               "FuncomIdFrom": impersonated, "UserNameTo": target["name"] or "",
               "Message": {"Body": body}, "TimeStamp": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
               "bUseSpoofedUserName": bool(sender.strip()), "SpoofedUserNameFrom": {"AuthorName": sender}}
    envelope = {"Content": json.dumps(content, ensure_ascii=False), "Type": "ECourierMessageType::TextChat"}
    payload = base64.b64encode(json.dumps(envelope, ensure_ascii=False).encode()).decode("ascii")
    recipient = base64.b64encode(target["fls"].encode()).decode("ascii")
    erlang = f"""
XName = rabbit_misc:r(<<"/">>, exchange, <<"chat.whispers">>),
X = rabbit_exchange:lookup_or_die(XName),
P = {{list_to_atom("P_basic"), <<"Content">>, undefined, [], undefined, undefined, undefined,
      undefined, undefined, <<"dst-{uuid4().hex}">>, undefined, <<"12">>, <<"fls">>, <<"fls_backend">>, undefined}},
Content = rabbit_basic:build_content(P, base64:decode(<<"{payload}">>)),
{{ok, Msg}} = rabbit_basic:message(XName, base64:decode(<<"{recipient}">>), Content),
[_ | _] = rabbit_exchange:route(X, Msg, #{{return_binding_keys => true}}),
ok = rabbit_queue_type:publish_at_most_once(X, Msg),
{{ok,enqueued}}.
"""
    output = world.podman("exec", "--user", "100:101", broker, "/opt/rabbitmq/sbin/rabbitmqctl",
                         "eval", erlang, capture=True, check=False, timeout=12)
    if output.returncode or "{ok,enqueued}" not in "".join(output.stdout.split()):
        raise ValueError("The selected game's broker could not route the whisper. Check the recipient is still online.")


def send_item_batch(broker, fls_id, entries, *, spacing_ms=0):
    auth = command_auth(broker)
    delay = f"timer:sleep({spacing_ms})," if spacing_ms else ""
    messages = []
    for entry in entries:
        encoded = encode_command(auth, {
            "ServerCommand": "AddItemToInventory", "PlayerId": fls_id,
            "ItemName": entry["template"], "Quantity": entry["quantity"], "Durability": 1.0,
        })
        messages.append(f'{{<<"dst-{uuid4().hex}">>, <<"{encoded}">>}}')
    erlang = f"""
XName = rabbit_misc:r(<<"/">>, exchange, <<"heartbeats">>),
X = rabbit_exchange:lookup_or_die(XName),
Messages = [{",".join(messages)}],
Publish = fun ({{Id, Data}}) ->
    P = {{list_to_atom("P_basic"), <<"Content">>, undefined, [], undefined, undefined, undefined,
          undefined, undefined, Id, undefined, undefined, <<"fls">>, <<"fls_backend">>, undefined}},
    Content = rabbit_basic:build_content(P, base64:decode(Data)),
    {{ok, Msg}} = rabbit_basic:message(XName, <<"notifications">>, Content),
    case rabbit_exchange:route(X, Msg, #{{return_binding_keys => true}}) of
        [] -> $0;
        [_ | _] -> case rabbit_queue_type:publish_at_most_once(X, Msg) of ok -> $1; _ -> $0 end
    end
end,
{{dst_item_batch, list_to_binary(lists:map(fun (Message) ->
    Result = Publish(Message),
    {delay}
    Result
end, Messages))}}.
"""
    try:
        result = world.podman("exec", "--user", "100:101", broker, "/opt/rabbitmq/sbin/rabbitmqctl",
                              "eval", erlang, capture=True, check=False, timeout=20 + len(entries) * spacing_ms / 1000)
    except subprocess.TimeoutExpired:
        raise ValueError("Broker delivery could not be confirmed. Check the player's inventory before retrying.") from None
    receipts = re.findall(r'\{dst_item_batch,\s*<<"([01]+)">>\}', result.stdout)
    if result.returncode or len(receipts) != 1 or len(receipts[0]) != len(entries):
        raise ValueError("Broker delivery could not be confirmed. Check the player's inventory before retrying.")
    return [item == "1" for item in receipts[0]]
