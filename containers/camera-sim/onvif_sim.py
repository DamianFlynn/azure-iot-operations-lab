#!/usr/bin/env python3
"""A SIMULATED ONVIF camera: the control and event half. Standard library only.

It answers the SOAP calls an ONVIF client needs to connect to one camera, read its media profiles and pull its
events. The video half is MediaMTX with an ffmpeg test pattern in the same container (see mediamtx.yml).
There is no camera and no footage: motion and tamper are raised on a timer.

Lab only: no authentication, plain HTTP, no PTZ, no settings can be changed. Anything it doesn't implement gets an
ONVIF "ActionNotSupported" fault and a log line, so the log shows exactly which calls a client makes.

  CAMERA_HOST     name or address clients use to reach this camera (it goes into every URL it hands out)
  MOTION_EVERY / MOTION_FOR    seconds between motion starts, and how long each lasts (default 30 / 8)
  TAMPER_EVERY / TAMPER_FOR    the same for tampering (default 300 / 5)
"""
import os
import queue
import re
import subprocess
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.etree import ElementTree

HOST = os.environ.get("CAMERA_HOST", "localhost")
PORT = int(os.environ.get("ONVIF_PORT", "8000"))
RTSP_PORT = int(os.environ.get("RTSP_PORT", "8554"))
BASE = f"http://{HOST}:{PORT}/onvif"
PROFILES = [  # token, name, rtsp path, width, height, fps, kbit/s
    ("main", "MainStream", "main", 1280, 720, 10, 1500),
    ("sub", "SubStream", "sub", 640, 360, 5, 400),
]
TOPICS = {  # topic: (data item name, seconds between starts, seconds it lasts)
    "tns1:RuleEngine/CellMotionDetector/Motion": (
        "IsMotion", int(os.environ.get("MOTION_EVERY", "30")), int(os.environ.get("MOTION_FOR", "8"))),
    "tns1:RuleEngine/TamperDetector/Tamper": (
        "IsTamper", int(os.environ.get("TAMPER_EVERY", "300")), int(os.environ.get("TAMPER_FOR", "5"))),
}
NS = ('xmlns:s="http://www.w3.org/2003/05/soap-envelope" xmlns:wsa="http://www.w3.org/2005/08/addressing" '
      'xmlns:tds="http://www.onvif.org/ver10/device/wsdl" xmlns:trt="http://www.onvif.org/ver10/media/wsdl" '
      'xmlns:tev="http://www.onvif.org/ver10/events/wsdl" xmlns:wsnt="http://docs.oasis-open.org/wsn/b-2" '
      'xmlns:wstop="http://docs.oasis-open.org/wsn/t-1" xmlns:tns1="http://www.onvif.org/ver10/topics" '
      'xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:tt="http://www.onvif.org/ver10/schema" '
      'xmlns:ter="http://www.onvif.org/ver10/error"')

state = {t: False for t in TOPICS}
subscriptions = {}   # id -> queue of NotificationMessage XML
lock = threading.Lock()


def now(offset=0):
    return (datetime.now(timezone.utc) + timedelta(seconds=offset)).strftime("%Y-%m-%dT%H:%M:%SZ")


def log(text):
    print(f"{now()} {text}", flush=True)


def notification(topic, operation):
    item = TOPICS[topic][0]
    return (f'<wsnt:NotificationMessage><wsnt:Topic Dialect="http://www.onvif.org/ver10/tev/topicExpression/ConcreteSet">'
            f'{topic}</wsnt:Topic><wsnt:Message><tt:Message UtcTime="{now()}" PropertyOperation="{operation}"><tt:Source>'
            f'<tt:SimpleItem Name="VideoSourceConfigurationToken" Value="vsc0"/>'
            f'<tt:SimpleItem Name="VideoAnalyticsConfigurationToken" Value="vac0"/>'
            f'<tt:SimpleItem Name="Rule" Value="lab"/></tt:Source><tt:Data>'
            f'<tt:SimpleItem Name="{item}" Value="{str(state[topic]).lower()}"/></tt:Data></tt:Message></wsnt:Message>'
            f'</wsnt:NotificationMessage>')


def event_loop(topic):
    _, every, lasts = TOPICS[topic]
    while True:
        for value, seconds in ((False, every - lasts), (True, lasts)):
            with lock:
                if state[topic] != value:
                    state[topic] = value
                    log(f"EVENT {topic} {value}")
                    for q in subscriptions.values():
                        q.put(notification(topic, "Changed"))
            time.sleep(seconds)


# ---------- answers ----------
def system_date(_):
    t = datetime.now(timezone.utc)
    return (f"<tds:GetSystemDateAndTimeResponse><tds:SystemDateAndTime><tt:DateTimeType>NTP</tt:DateTimeType>"
            f"<tt:DaylightSavings>false</tt:DaylightSavings><tt:TimeZone><tt:TZ>UTC0</tt:TZ></tt:TimeZone>"
            f"<tt:UTCDateTime><tt:Time><tt:Hour>{t.hour}</tt:Hour><tt:Minute>{t.minute}</tt:Minute>"
            f"<tt:Second>{t.second}</tt:Second></tt:Time><tt:Date><tt:Year>{t.year}</tt:Year><tt:Month>{t.month}</tt:Month>"
            f"<tt:Day>{t.day}</tt:Day></tt:Date></tt:UTCDateTime></tds:SystemDateAndTime></tds:GetSystemDateAndTimeResponse>")


def device_information(_):
    return ("<tds:GetDeviceInformationResponse><tds:Manufacturer>Lab</tds:Manufacturer><tds:Model>SIMULATED camera</tds:Model>"
            "<tds:FirmwareVersion>1.0</tds:FirmwareVersion><tds:SerialNumber>SIM-0001</tds:SerialNumber>"
            "<tds:HardwareId>camera-sim</tds:HardwareId></tds:GetDeviceInformationResponse>")


def capabilities(_):
    return (f"<tds:GetCapabilitiesResponse><tds:Capabilities><tt:Device><tt:XAddr>{BASE}/device_service</tt:XAddr></tt:Device>"
            f"<tt:Events><tt:XAddr>{BASE}/event_service</tt:XAddr><tt:WSSubscriptionPolicySupport>false</tt:WSSubscriptionPolicySupport>"
            f"<tt:WSPullPointSupport>true</tt:WSPullPointSupport>"
            f"<tt:WSPausableSubscriptionManagerInterfaceSupport>false</tt:WSPausableSubscriptionManagerInterfaceSupport></tt:Events>"
            f"<tt:Media><tt:XAddr>{BASE}/media_service</tt:XAddr><tt:StreamingCapabilities><tt:RTPMulticast>false</tt:RTPMulticast>"
            f"<tt:RTP_TCP>true</tt:RTP_TCP><tt:RTP_RTSP_TCP>true</tt:RTP_RTSP_TCP></tt:StreamingCapabilities></tt:Media>"
            f"</tds:Capabilities></tds:GetCapabilitiesResponse>")


def services(_):
    items = [("http://www.onvif.org/ver10/device/wsdl", "device_service"), ("http://www.onvif.org/ver10/media/wsdl", "media_service"),
             ("http://www.onvif.org/ver10/events/wsdl", "event_service")]
    return "<tds:GetServicesResponse>" + "".join(
        f"<tds:Service><tds:Namespace>{n}</tds:Namespace><tds:XAddr>{BASE}/{p}</tds:XAddr>"
        f"<tds:Version><tt:Major>2</tt:Major><tt:Minor>60</tt:Minor></tds:Version></tds:Service>" for n, p in items
    ) + "</tds:GetServicesResponse>"


def scopes(_):
    values = ["type/video_encoder", "Profile/Streaming", "name/camera-sim", "hardware/SIMULATED"]
    return "<tds:GetScopesResponse>" + "".join(
        f"<tds:Scopes><tt:ScopeDef>Fixed</tt:ScopeDef><tt:ScopeItem>onvif://www.onvif.org/{v}</tt:ScopeItem></tds:Scopes>" for v in values
    ) + "</tds:GetScopesResponse>"


def network_interfaces(_):
    # The connector for ONVIF asks for this during discovery and gives up without it. A locally administered, made-up MAC.
    return ("<tds:GetNetworkInterfacesResponse><tds:NetworkInterfaces token=\"eth0\"><tt:Enabled>true</tt:Enabled>"
            "<tt:Info><tt:Name>eth0</tt:Name><tt:HwAddress>02:00:00:00:00:01</tt:HwAddress><tt:MTU>1500</tt:MTU></tt:Info>"
            "<tt:IPv4><tt:Enabled>true</tt:Enabled><tt:Config><tt:DHCP>false</tt:DHCP></tt:Config></tt:IPv4>"
            "</tds:NetworkInterfaces></tds:GetNetworkInterfacesResponse>")


def profiles(_):
    out = ""
    for token, name, _path, w, h, fps, kbps in PROFILES:
        out += (f'<trt:Profiles token="{token}" fixed="true"><tt:Name>{name}</tt:Name>'
                f'<tt:VideoSourceConfiguration token="vsc0"><tt:Name>vsc0</tt:Name><tt:UseCount>2</tt:UseCount><tt:SourceToken>vs0</tt:SourceToken>'
                f'<tt:Bounds x="0" y="0" width="1280" height="720"/></tt:VideoSourceConfiguration>'
                f'<tt:VideoEncoderConfiguration token="vec-{token}"><tt:Name>vec-{token}</tt:Name><tt:UseCount>1</tt:UseCount>'
                f'<tt:Encoding>H264</tt:Encoding><tt:Resolution><tt:Width>{w}</tt:Width><tt:Height>{h}</tt:Height></tt:Resolution>'
                f'<tt:Quality>4</tt:Quality><tt:RateControl><tt:FrameRateLimit>{fps}</tt:FrameRateLimit><tt:EncodingInterval>1</tt:EncodingInterval>'
                f'<tt:BitrateLimit>{kbps}</tt:BitrateLimit></tt:RateControl><tt:H264><tt:GovLength>{fps}</tt:GovLength>'
                f'<tt:H264Profile>Baseline</tt:H264Profile></tt:H264><tt:Multicast><tt:Address><tt:Type>IPv4</tt:Type>'
                f'<tt:IPv4Address>0.0.0.0</tt:IPv4Address></tt:Address><tt:Port>0</tt:Port><tt:TTL>1</tt:TTL><tt:AutoStart>false</tt:AutoStart>'
                f'</tt:Multicast><tt:SessionTimeout>PT60S</tt:SessionTimeout></tt:VideoEncoderConfiguration></trt:Profiles>')
    return f"<trt:GetProfilesResponse>{out}</trt:GetProfilesResponse>"


def wanted_profile(body):
    m = re.search(r"ProfileToken[^>]*>([^<]+)<", body)
    return next((p for p in PROFILES if m and p[0] == m.group(1).strip()), PROFILES[0])


def media_uri(uri, kind):
    return (f"<trt:{kind}Response><trt:MediaUri><tt:Uri>{uri}</tt:Uri><tt:InvalidAfterConnect>false</tt:InvalidAfterConnect>"
            f"<tt:InvalidAfterReboot>false</tt:InvalidAfterReboot><tt:Timeout>PT60S</tt:Timeout></trt:MediaUri></trt:{kind}Response>")


def stream_uri(body):
    return media_uri(f"rtsp://{HOST}:{RTSP_PORT}/{wanted_profile(body)[2]}", "GetStreamUri")


def snapshot_uri(body):
    return media_uri(f"http://{HOST}:{PORT}/snapshot/{wanted_profile(body)[2]}.jpg", "GetSnapshotUri")


def video_sources(_):
    return ('<trt:GetVideoSourcesResponse><trt:VideoSources token="vs0"><tt:Framerate>10</tt:Framerate><tt:Resolution>'
            '<tt:Width>1280</tt:Width><tt:Height>720</tt:Height></tt:Resolution></trt:VideoSources></trt:GetVideoSourcesResponse>')


def event_properties(_):
    def message(item):
        return (f'<tt:MessageDescription IsProperty="true"><tt:Source><tt:SimpleItemDescription Name="VideoSourceConfigurationToken" Type="tt:ReferenceToken"/>'
                f'<tt:SimpleItemDescription Name="VideoAnalyticsConfigurationToken" Type="tt:ReferenceToken"/><tt:SimpleItemDescription Name="Rule" Type="xs:string"/>'
                f'</tt:Source><tt:Data><tt:SimpleItemDescription Name="{item}" Type="xs:boolean"/></tt:Data></tt:MessageDescription>')
    tree = ""
    for topic, (item, _e, _l) in TOPICS.items():
        detector, leaf = topic.split("/")[1:]
        tree += f'<{detector}><{leaf} wstop:topic="true">{message(item)}</{leaf}></{detector}>'
    return ("<tev:GetEventPropertiesResponse><tev:TopicNamespaceLocation>http://www.onvif.org/onvif/ver10/topics/topicns.xml</tev:TopicNamespaceLocation>"
            f"<wsnt:FixedTopicSet>true</wsnt:FixedTopicSet><wstop:TopicSet><tns1:RuleEngine>{tree}</tns1:RuleEngine></wstop:TopicSet>"
            "<wsnt:TopicExpressionDialect>http://www.onvif.org/ver10/tev/topicExpression/ConcreteSet</wsnt:TopicExpressionDialect>"
            "<wsnt:TopicExpressionDialect>http://docs.oasis-open.org/wsn/t-1/TopicExpression/Concrete</wsnt:TopicExpressionDialect>"
            "<tev:MessageContentFilterDialect>http://www.onvif.org/ver10/tev/messageContentFilter/ItemFilter</tev:MessageContentFilterDialect>"
            "<tev:MessageContentSchemaLocation>http://www.onvif.org/onvif/ver10/schema/onvif.xsd</tev:MessageContentSchemaLocation>"
            "</tev:GetEventPropertiesResponse>")


def event_capabilities(_):
    return ('<tev:GetServiceCapabilitiesResponse><tev:Capabilities WSSubscriptionPolicySupport="false" '
            'WSPausableSubscriptionManagerInterfaceSupport="false" MaxNotificationProducers="4" MaxPullPoints="8"/></tev:GetServiceCapabilitiesResponse>')


def create_pull_point(_):
    sid = uuid.uuid4().hex[:8]
    with lock:
        q = subscriptions[sid] = queue.Queue(maxsize=0)
        for topic in TOPICS:  # a property event: a new subscriber gets the current state first
            q.put(notification(topic, "Initialized"))
    return (f"<tev:CreatePullPointSubscriptionResponse><tev:SubscriptionReference><wsa:Address>{BASE}/subscription/{sid}</wsa:Address>"
            f"</tev:SubscriptionReference><wsnt:CurrentTime>{now()}</wsnt:CurrentTime><wsnt:TerminationTime>{now(600)}</wsnt:TerminationTime>"
            f"</tev:CreatePullPointSubscriptionResponse>")


def seconds(text, default):
    m = re.search(r"PT(?:(\d+)M)?(?:(\d+)(?:\.\d+)?S)?", text)
    return int(m.group(1) or 0) * 60 + int(m.group(2) or 0) if m and (m.group(1) or m.group(2)) else default


def pull_messages(body, sid):
    q = subscriptions.get(sid)
    if q is None:
        return None
    wait = min(seconds(body, 10), 60)
    limit = int((re.search(r"MessageLimit[^>]*>(\d+)<", body) or [0, "100"])[1])
    out = []
    try:
        out.append(q.get(timeout=wait))
        while len(out) < limit:
            out.append(q.get_nowait())
    except queue.Empty:
        pass
    return (f"<tev:PullMessagesResponse><tev:CurrentTime>{now()}</tev:CurrentTime><tev:TerminationTime>{now(600)}</tev:TerminationTime>"
            f"{''.join(out)}</tev:PullMessagesResponse>")


def renew(_):
    return f"<wsnt:RenewResponse><wsnt:TerminationTime>{now(600)}</wsnt:TerminationTime><wsnt:CurrentTime>{now()}</wsnt:CurrentTime></wsnt:RenewResponse>"


ANSWERS = {
    "GetSystemDateAndTime": system_date, "GetDeviceInformation": device_information, "GetCapabilities": capabilities,
    "GetServices": services, "GetNetworkInterfaces": network_interfaces, "GetScopes": scopes, "GetProfiles": profiles, "GetStreamUri": stream_uri,
    "GetSnapshotUri": snapshot_uri, "GetVideoSources": video_sources, "GetEventProperties": event_properties,
    "CreatePullPointSubscription": create_pull_point, "Renew": renew,
    "SetSynchronizationPoint": lambda _: "<tev:SetSynchronizationPointResponse/>",
}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def reply(self, status, data, content_type):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/healthz":
            return self.reply(200, b"ok", "text/plain")
        m = re.fullmatch(r"/snapshot/(main|sub)\.jpg", self.path)
        if not m:
            return self.reply(404, b"", "text/plain")
        shot = subprocess.run(["ffmpeg", "-v", "error", "-rtsp_transport", "tcp", "-i", f"rtsp://127.0.0.1:{RTSP_PORT}/{m[1]}",
                               "-frames:v", "1", "-f", "mjpeg", "-"], capture_output=True, timeout=20)
        self.reply(200 if shot.stdout else 503, shot.stdout, "image/jpeg")

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        body = raw.decode("utf-8", "replace")
        try:
            # Requests come from inside the lab cluster; ElementTree resolves no external entities.
            call = list(ElementTree.fromstring(raw).find("{http://www.w3.org/2003/05/soap-envelope}Body"))[0].tag
            space, name = call[1:].split("}")
        except Exception:  # noqa: BLE001  (anything malformed is a client error)
            return self.reply(400, b"", "text/plain")
        sid = self.path.rsplit("/", 1)[-1]
        header = ""
        if name == "PullMessages":
            answer = pull_messages(body, sid)
            header = "http://www.onvif.org/ver10/events/wsdl/PullPointSubscription/PullMessagesResponse"
        elif name == "Unsubscribe":
            subscriptions.pop(sid, None)
            answer = "<wsnt:UnsubscribeResponse/>"
        elif name == "GetServiceCapabilities":
            answer = event_capabilities(body) if "events" in space else None
        else:
            answer = ANSWERS[name](body) if name in ANSWERS else None
        if name != "PullMessages":
            log(f"{'ok ' if answer else 'NOT SUPPORTED '}{name} ({space.split('/')[-2]}) {self.path}")
        status = 200
        if answer is None:
            status = 400
            answer = ("<s:Fault><s:Code><s:Value>s:Receiver</s:Value><s:Subcode><s:Value>ter:ActionNotSupported</s:Value></s:Subcode></s:Code>"
                      f'<s:Reason><s:Text xml:lang="en">{name} is not implemented by the simulator</s:Text></s:Reason></s:Fault>')
        relates = re.search(r"MessageID[^>]*>([^<]+)<", body)
        head = (f"<wsa:Action>{header}</wsa:Action>" if header else "") + (f"<wsa:RelatesTo>{relates[1]}</wsa:RelatesTo>" if relates else "")
        xml = f'<?xml version="1.0" encoding="UTF-8"?><s:Envelope {NS}><s:Header>{head}</s:Header><s:Body>{answer}</s:Body></s:Envelope>'
        try:
            self.reply(status, xml.encode(), "application/soap+xml; charset=utf-8")
        except BrokenPipeError:
            pass


if __name__ == "__main__":
    for t in TOPICS:
        threading.Thread(target=event_loop, args=(t,), daemon=True).start()
    log(f"SIMULATED ONVIF camera on {BASE}/device_service, video on rtsp://{HOST}:{RTSP_PORT}/(main|sub)")
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
