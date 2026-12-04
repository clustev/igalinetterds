#!/usr/bin/env python3
"""Small JSON bridge to Impacket's documented MS-TSTS RPC bindings."""

import json
import errno
import struct
import socket
import sys
import time
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone


def emit(value):
    sys.stdout.write(json.dumps(value, ensure_ascii=False, separators=(",", ":")))
    sys.stdout.flush()


def clean(value):
    if value is None:
        return ""
    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace").replace("\x00", "").strip()
    return str(value).replace("\x00", "").strip()


def is_transient_network_error(error):
    transient_errnos = {
        errno.EHOSTUNREACH,
        errno.ENETUNREACH,
        errno.ETIMEDOUT,
        errno.ECONNREFUSED,
        errno.ECONNRESET,
    }
    current = error
    visited = set()
    while current is not None and id(current) not in visited:
        visited.add(id(current))
        if isinstance(current, OSError) and current.errno in transient_errnos:
            return True
        current = current.__cause__ or current.__context__

    detail = str(error).casefold()
    return any(marker in detail for marker in (
        "no route to host",
        "network is unreachable",
        "timed out",
        "connection refused",
        "connection reset",
        "temporary failure in name resolution",
    ))


def encode_time(value):
    if not isinstance(value, datetime) or value.year <= 1601:
        return None
    return value.strftime("%Y-%m-%dT%H:%M:%SZ")


def connect(request):
    from impacket.smbconnection import SMBConnection

    host = request.get("host", "").strip()
    username = request.get("username", "").strip()
    domain = request.get("domain", "").strip()
    password = request.get("password", "")
    if not host or not username:
        raise ValueError("Укажите имя Session Host и пользователя домена.")

    for attempt in range(3):
        connection = None
        try:
            connection = SMBConnection(host, host, sess_port=445)
            connection.login(username, password, domain)
            return connection
        except Exception as error:
            if connection is not None:
                try:
                    connection.close()
                except Exception:
                    pass
            if attempt == 2 or not is_transient_network_error(error):
                raise
            time.sleep(0.5 * (attempt + 1))


def load_sessions(request):
    from impacket.dcerpc.v5 import tsts as TSTS

    host = request["host"].strip()
    connection = connect(request)
    try:
        sessions = {}
        with TSTS.TermSrvEnumeration(connection, host, False) as enumeration:
            handle = enumeration.hRpcOpenEnum()
            try:
                result = enumeration.hRpcGetEnumResult(handle, Level=1)["ppSessionEnumResult"]
            finally:
                enumeration.hRpcCloseEnum(handle)

        for item in result:
            raw = item["SessionInfo"]["SessionEnum_Level1"]
            session_id = int(raw["SessionId"])
            state_text = TSTS.enum2value(TSTS.WINSTATIONSTATECLASS, raw["State"])
            state_text = state_text.split("_")[-1].lower()
            state = "active" if "active" in state_text else (
                "disconnected" if "disconnected" in state_text else "unknown"
            )
            sessions[session_id] = {
                "sessionID": session_id,
                "sessionName": clean(raw["Name"]),
                "state": state,
                "username": "",
                "domain": "",
                "clientName": "",
                "clientAddress": "",
                "logonTime": None,
            }

        if sessions:
            with TSTS.TermSrvSession(connection, host, False) as term:
                with TSTS.RCMPublic(connection, host, False) as rcm:
                    for session_id, session in sessions.items():
                        try:
                            info = term.hRpcGetSessionInformationEx(session_id)["LSMSessionInfoExPtr"]["LSM_SessionInfo_Level1"]
                            session["username"] = clean(info["UserName"])
                            session["domain"] = clean(info["DomainName"])
                            session["logonTime"] = encode_time(info["LogonTime"])
                        except Exception:
                            pass

                        try:
                            response = rcm.hRpcGetClientData(session_id)
                            client = response["ppBuff"] if response else None
                            if isinstance(client, TSTS.WINSTATIONCLIENT):
                                session["clientName"] = clean(client["ClientName"])
                                session["clientAddress"] = clean(client["ClientAddress"])
                                if not session["username"]:
                                    session["username"] = clean(client["UserName"])
                                if not session["domain"]:
                                    session["domain"] = clean(client["Domain"])
                        except Exception:
                            pass

        return {
            "ok": True,
            "sessions": [dict(value, host=host, collection="") for value in sessions.values()],
        }
    finally:
        connection.close()


def create_invitation(request):
    from impacket.dcerpc.v5 import tsts as TSTS

    host = request["host"].strip()
    session_id = int(request["sessionID"])
    control = (
        TSTS.SHADOW_CONTROL_REQUEST.enumItems.SHADOW_CONTROL_REQUEST_TAKECONTROL
        if request.get("control")
        else TSTS.SHADOW_CONTROL_REQUEST.enumItems.SHADOW_CONTROL_REQUEST_VIEW
    )
    permission_request = (
        TSTS.SHADOW_PERMISSION_REQUEST.enumItems.SHADOW_PERMISSION_REQUEST_REQUESTPERMISSION
        if request.get("requestPermission", True)
        else TSTS.SHADOW_PERMISSION_REQUEST.enumItems.SHADOW_PERMISSION_REQUEST_SILENT
    )

    connection = connect(request)
    try:
        with TSTS.SessEnvPublicRpc(connection, host, False) as shadow_rpc:
            response = shadow_rpc.hRpcShadow2(session_id, control, permission_request, 8192)

        rpc_error = int(response["ErrorCode"])
        if rpc_error != 0:
            raise RuntimeError(f"Ошибка RPC RpcShadow2: код 0x{rpc_error & 0xFFFFFFFF:08X}.")

        permission = int(response["pePermission"])
        allowed = TSTS.SHADOW_REQUEST_RESPONSE.enumItems.SHADOW_REQUEST_RESPONSE_ALLOW.value
        if permission != allowed:
            responses = TSTS.SHADOW_REQUEST_RESPONSE.enumItems
            errors = {
                responses.SHADOW_REQUEST_RESPONSE_DECLINE.value:
                    "Пользователь отклонил запрос теневого доступа.",
                responses.SHADOW_REQUEST_RESPONSE_POLICY_PERMISSION_REQUIRED.value:
                    "Политика RDS требует согласие пользователя. Доступ без запроса не разрешён.",
                responses.SHADOW_REQUEST_RESPONSE_POLICY_DISABLED.value:
                    "Теневой доступ отключён политикой RDS на сервере.",
                responses.SHADOW_REQUEST_RESPONSE_POLICY_VIEW_ONLY.value:
                    "Политика RDS разрешает только просмотр сессии.",
                responses.SHADOW_REQUEST_RESPONSE_POLICY_VIEW_ONLY_PERMISSION_REQUIRED.value:
                    "Политика RDS разрешает только просмотр и требует согласие пользователя.",
                responses.SHADOW_REQUEST_RESPONSE_SESSION_ALREADY_CONTROLLED.value:
                    "Эта сессия уже управляется другим теневым подключением.",
            }
            message = errors.get(permission, f"Сервер отклонил теневой запрос (код {permission}).")
            return {"ok": False, "error": message}

        invitation = clean(response["pszInvitation"])
        root = ET.fromstring(invitation)
        if root.tag != "E":
            raise ValueError("Сервер вернул приглашение неизвестного формата.")
        return {"ok": True, "invitation": invitation}
    finally:
        connection.close()


def with_legacy_server(request, action):
    from impacket.dcerpc.v5 import tsts as TSTS

    host = request["host"].strip()
    connection = connect(request)
    try:
        with TSTS.LegacyAPI(connection, host, False) as legacy:
            server_handle = legacy.hRpcWinStationOpenServer()
            if server_handle is None:
                raise PermissionError("Не удалось открыть интерфейс управления RDS-сервером.")
            try:
                return action(TSTS, legacy, server_handle)
            finally:
                try:
                    legacy.hRpcWinStationCloseServer(server_handle)
                except Exception:
                    pass
    finally:
        connection.close()


def send_session_message(request):
    from impacket.dcerpc.v5 import tsts as TSTS

    session_id = int(request["sessionID"])
    host = request["host"].strip()
    title = str(request.get("title", "")).strip()
    message = str(request.get("message", "")).strip()
    if not title or not message:
        raise ValueError("Укажите заголовок и текст сообщения.")
    if len(title) > 1023 or len(message) > 1023:
        raise ValueError("Заголовок и текст сообщения должны быть не длиннее 1023 символов.")

    stage = "подключение по SMB"
    connection = None
    try:
        connection = connect(request)
        stage = "подключение к RPC-интерфейсу TermSrvSession"
        with TSTS.TermSrvSession(connection, host, False) as term:
            stage = "открытие целевой сессии"
            session_handle = term.hRpcOpenSession(session_id)
            try:
                stage = "вызов RpcShowMessageBox"
                response = term.hRpcShowMessageBox(
                    session_handle,
                    title,
                    message,
                    Style=0,
                    Timeout=0,
                    DoNotWait=True,
                )
                error_code = int(response["ErrorCode"])
                if error_code != 0:
                    raise PermissionError(
                        f"RDS не принял сообщение (код 0x{error_code & 0xFFFFFFFF:08X}). "
                        "Проверьте право WINSTATION_MSG для этой сессии."
                    )

                response_code = int(response["pulResponse"])
                queued_code = TSTS.MSGBOX_ENUM.enumItems.IDASYNC.value
                if response_code != queued_code:
                    raise RuntimeError(f"RDS не подтвердил очередь сообщения (код {response_code}).")
                return {
                    "ok": True,
                    "messageResult": {
                        "rpcMethod": "TermSrvSession.RpcShowMessageBox",
                        "server": host,
                        "sessionID": session_id,
                        "queued": True,
                        "responseCode": response_code,
                        "errorCode": error_code,
                    },
                }
            finally:
                try:
                    term.hRpcCloseSession(session_handle)
                except Exception:
                    pass
    except Exception as error:
        detail = str(error) or error.__class__.__name__
        password = str(request.get("password", ""))
        if password:
            detail = detail.replace(password, "••••")
        raise RuntimeError(f"{stage}: {detail}") from error
    finally:
        if connection is not None:
            connection.close()


def disconnect_session(request):
    session_id = int(request["sessionID"])

    def disconnect(TSTS, legacy, server_handle):
        response = legacy.hRpcWinStationDisconnect(server_handle, session_id, False)
        if not response["ErrorCode"]:
            raise RuntimeError(f"Сервер не отключил сессию (код {response['pResult']}).")

    with_legacy_server(request, disconnect)
    return {"ok": True}


def logoff_session(request):
    from impacket.dcerpc.v5 import tsts as TSTS

    host = request["host"].strip()
    session_id = int(request["sessionID"])
    connection = connect(request)
    try:
        with TSTS.TermSrvSession(connection, host, False) as term:
            session_handle = term.hRpcOpenSession(session_id)
            try:
                response = term.hRpcLogoff(session_handle)
                if int(response["ErrorCode"]) != 0:
                    raise RuntimeError(f"Сервер не завершил сеанс (код {response['ErrorCode']}).")
            finally:
                try:
                    term.hRpcCloseSession(session_handle)
                except Exception:
                    pass
    finally:
        connection.close()
    return {"ok": True}


def list_session_processes(request):
    session_id = int(request["sessionID"])

    def enumerate_processes(TSTS, legacy, server_handle):
        processes = []
        for entry in legacy.hRpcWinStationGetAllProcesses(server_handle):
            info = entry.getProcessInfo()
            if int(info["SessionId"]) != session_id:
                continue
            name = clean(info["ImageName"].getValue()) or "(без имени)"
            processes.append({
                "processID": int(info["UniqueProcessId"]),
                "name": name,
            })
        return processes

    return {"ok": True, "processes": with_legacy_server(request, enumerate_processes)}


def get_session_details(request):
    from impacket.dcerpc.v5 import tsts as TSTS

    host = request["host"].strip()
    session_id = int(request["sessionID"])
    connection = connect(request)
    try:
        with TSTS.TermSrvSession(connection, host, False) as term:
            raw = term.hRpcGetSessionInformationEx(session_id)["LSMSessionInfoExPtr"]["LSM_SessionInfo_Level1"]
            state = TSTS.enum2value(TSTS.WINSTATIONSTATECLASS, raw["SessionState"])
            return {
                "ok": True,
                "details": {
                    "sessionName": clean(raw["SessionName"]),
                    "sessionState": state.split("_")[-1],
                    "connectTime": encode_time(raw["ConnectTime"]),
                    "disconnectTime": encode_time(raw["DisconnectTime"]),
                    "lastInputTime": encode_time(raw["LastInputTime"]),
                    "protocolDataSize": int(raw["ProtocolDataSize"]),
                },
            }
    finally:
        connection.close()


def event_strings(record, offset, count):
    values = []
    position = offset
    for _ in range(count):
        end = position
        while end + 1 < len(record) and record[end:end + 2] != b"\x00\x00":
            end += 2
        if end + 1 >= len(record):
            break
        values.append(record[position:end].decode("utf-16le", errors="replace"))
        position = end + 2
    return values


def parse_security_records(data, username, limit=50):
    event_names = {
        4624: "Успешный вход",
        4625: "Неудачный вход",
        4634: "Выход",
        4647: "Выход пользователя",
        4778: "Повторное подключение RDP",
        4779: "Отключение RDP",
    }
    logon_types = {
        "2": "Интерактивный",
        "3": "Сетевой",
        "4": "Пакетный",
        "5": "Служба",
        "7": "Разблокировка",
        "8": "Сетевой (открытый текст)",
        "9": "Новые учётные данные",
        "10": "Удалённый интерактивный",
        "11": "Кэшированный интерактивный",
    }
    wanted_user = username.casefold()
    events = []
    position = 0
    while position + 56 <= len(data) and len(events) < limit:
        length = struct.unpack_from("<L", data, position)[0]
        if length < 56 or position + length > len(data):
            break
        record = data[position:position + length]
        fields = struct.unpack_from("<LLLLLLHHHHLLLLLL", record, 0)
        record_number, time_generated, raw_event_id = fields[2], fields[3], fields[5]
        num_strings, string_offset = fields[7], fields[11]
        event_id = raw_event_id & 0xFFFF
        values = event_strings(record, string_offset, num_strings) if string_offset else []

        user_index = domain_index = logon_index = ip_index = None
        if event_id == 4624:
            user_index, domain_index, logon_index, ip_index = 5, 6, 8, 18
        elif event_id == 4625:
            user_index, domain_index, logon_index, ip_index = 5, 6, 10, 19
        elif event_id in (4634, 4647):
            user_index, domain_index, logon_index = 1, 2, 4
        elif event_id in (4778, 4779):
            user_index, domain_index, ip_index = 0, 1, 5

        if user_index is not None and user_index < len(values):
            event_user = values[user_index].strip()
            if event_user and event_user.casefold() == wanted_user:
                domain = values[domain_index].strip() if domain_index is not None and domain_index < len(values) else ""
                raw_type = values[logon_index].strip() if logon_index is not None and logon_index < len(values) else ""
                ip = values[ip_index].strip() if ip_index is not None and ip_index < len(values) else ""
                timestamp = datetime.fromtimestamp(time_generated, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
                events.append({
                    "recordNumber": int(record_number),
                    "eventID": event_id,
                    "eventName": event_names[event_id],
                    "time": timestamp,
                    "username": event_user,
                    "domain": domain,
                    "logonType": logon_types.get(raw_type, raw_type),
                    "ipAddress": ip if ip not in ("-", "::1", "127.0.0.1") else "",
                })
        position += length
    return events


def load_login_history(request):
    from impacket.dcerpc.v5 import even, transport
    from impacket.dcerpc.v5.dtypes import RPC_UNICODE_STRING

    host = request["host"].strip()
    username = request.get("sessionUsername", "").strip()
    limit = min(max(int(request.get("limit", 100)), 10), 500)
    if not username:
        raise ValueError("У выбранной сессии не определено имя пользователя.")
    connection = None
    dce = None
    handle = None
    stage = "подключение по SMB"
    try:
        connection = connect(request)
        stage = "подключение к службе удалённых журналов"
        rpc_transport = transport.DCERPCTransportFactory(rf"ncacn_np:{host}[\pipe\eventlog]")
        rpc_transport.set_smb_connection(connection)
        dce = rpc_transport.get_dce_rpc()
        dce.connect()
        dce.bind(even.MSRPC_UUID_EVEN)

        stage = "открытие журнала Security"
        log_name = RPC_UNICODE_STRING()
        log_name["Data"] = "Security"
        empty_name = RPC_UNICODE_STRING()
        empty_name["Data"] = ""
        opened = even.hElfrOpenELW(dce, log_name, empty_name)
        handle = opened["LogHandle"]
        stage = "чтение журнала Security"
        record_count = even.hElfrNumberOfRecords(dce, handle)
        count = int(record_count["NumberOfRecords"])
        if count == 0:
            return {"ok": True, "loginEvents": []}
        oldest_record = even.hElfrOldestRecordNumber(dce, handle)
        latest_record = int(oldest_record["OldestRecordNumber"]) + count - 1
        oldest = int(oldest_record["OldestRecordNumber"])
        cursor = latest_record
        events_by_record = {}
        previous_cursor = None
        for _ in range(64):
            response = even.hElfrReadELW(
                dce,
                logHandle=handle,
                readFlags=even.EVENTLOG_SEEK_READ | even.EVENTLOG_BACKWARDS_READ,
                recordOffset=cursor,
                numberOfBytesToRead=even.MAX_BATCH_BUFF,
            )
            raw_buffer = response["Buffer"]["Data"]
            if isinstance(raw_buffer, str):
                raw_buffer = raw_buffer.encode("latin-1", errors="replace")
            raw_buffer = bytes(raw_buffer)[:int(response["NumberOfBytesRead"])]
            if not raw_buffer:
                break

            position = 0
            batch_record_numbers = []
            while position + 56 <= len(raw_buffer):
                length = struct.unpack_from("<L", raw_buffer, position)[0]
                if length < 56 or position + length > len(raw_buffer):
                    break
                batch_record_numbers.append(struct.unpack_from("<L", raw_buffer, position + 8)[0])
                position += length
            if not batch_record_numbers:
                break

            for event in parse_security_records(raw_buffer, username, limit=limit - len(events_by_record)):
                events_by_record[event["recordNumber"]] = event
            if len(events_by_record) >= limit:
                break
            next_cursor = min(batch_record_numbers) - 1
            if next_cursor < oldest or next_cursor == previous_cursor or next_cursor >= cursor:
                break
            previous_cursor = cursor
            cursor = next_cursor

        events = sorted(events_by_record.values(), key=lambda event: event["recordNumber"], reverse=True)
        return {"ok": True, "loginEvents": events[:limit]}
    except Exception as error:
        detail = str(error) or error.__class__.__name__
        normalized = detail.casefold()
        denied = any(marker in normalized for marker in (
            "rpc_s_access_denied", "access_denied", "access denied", "0xc0000022", "0x00000005"
        ))
        if denied:
            domain = request.get("domain", "").strip()
            login = request.get("username", "").strip()
            account = f"{domain}\\{login}" if domain else login
            if stage == "открытие журнала Security":
                message = (
                    f"На сервере {host} учётной записи {account} запрещено читать журнал Security. "
                    "Нужны права чтения именно этого журнала. Проверьте также правило брандмауэра "
                    "«Удалённое управление журналами». Политика «Управление аудитом и журналом безопасности» "
                    "даёт расширенные полномочия, включая очистку журнала; для read-only доступа администратор "
                    "может настроить ACL журнала."
                )
            else:
                message = (
                    f"Сервер {host} отклонил удалённый доступ к журналам на этапе «{stage}». "
                    "Проверьте правило брандмауэра «Удалённое управление журналами» и разрешения учётной записи. "
                    f"Ответ сервера: {detail}"
                )
            raise PermissionError(message) from error
        raise RuntimeError(f"Не удалось выполнить этап «{stage}»: {detail}") from error
    finally:
        if dce is not None:
            if handle is not None:
                try:
                    even.hElfrCloseEL(dce, handle)
                except Exception:
                    pass
            try:
                dce.disconnect()
            except Exception:
                pass
        if connection is not None:
            connection.close()


def load_server_info(request):
    host = request["host"].strip()
    connection = connect(request)
    try:
        operating_system = clean(connection.getServerOS()) or "Не определена"
        try:
            addresses = socket.getaddrinfo(host, None, family=socket.AF_INET, type=socket.SOCK_STREAM)
            address = addresses[0][4][0] if addresses else ""
        except OSError:
            address = ""
        return {"ok": True, "serverInfo": {"ipAddress": address, "operatingSystem": operating_system}}
    finally:
        connection.close()


def wmi_query(target, request, namespace, query):
    from impacket.dcerpc.v5.dcom import wmi
    from impacket.dcerpc.v5.dcomrt import DCOMConnection
    from impacket.dcerpc.v5.dtypes import NULL

    dcom = DCOMConnection(
        target,
        request.get("username", ""),
        request.get("password", ""),
        request.get("domain", ""),
        oxidResolver=False,
    )
    login = None
    services = None
    enumeration = None
    try:
        interface = dcom.CoCreateInstanceEx(wmi.CLSID_WbemLevel1Login, wmi.IID_IWbemLevel1Login)
        login = wmi.IWbemLevel1Login(interface)
        services = login.NTLMLogin(f"//./{namespace}", NULL, NULL)
        enumeration = services.ExecQuery(query, wmi.WBEM_FLAG_FORWARD_ONLY, NULL)
        rows = []
        while True:
            objects = enumeration.Next(0xFFFFFFFF, 64)
            if not objects:
                break
            for item in objects:
                properties = item.getProperties()
                rows.append({
                    str(name).casefold(): record.get("value")
                    for name, record in properties.items()
                })
                try:
                    item.RemRelease()
                except Exception:
                    pass
        return rows
    finally:
        for item in (enumeration, services, login):
            if item is not None:
                try:
                    item.RemRelease()
                except Exception:
                    pass
        dcom.disconnect()


def wmi_datetime(value):
    raw = clean(value)
    if len(raw) < 25 or raw[14] != ".":
        return None
    try:
        local_time = datetime.strptime(raw[:14], "%Y%m%d%H%M%S")
        offset_minutes = int(raw[22:25])
        sign = -1 if raw[21] == "-" else 1
        utc_time = local_time.replace(tzinfo=timezone.utc) - timedelta(minutes=sign * offset_minutes)
        return encode_time(utc_time)
    except Exception:
        return None


def load_broker_servers(request):
    broker = request["host"].strip()
    server_rows = wmi_query(
        broker, request, "root/cimv2/rdms",
        "SELECT Name, CollectionAlias FROM Win32_RDSHServer",
    )
    collection_rows = wmi_query(
        broker, request, "root/cimv2/rdms",
        "SELECT Alias, Name FROM Win32_RDSHCollection",
    )
    names = {
        clean(row.get("alias")).casefold(): clean(row.get("name"))
        for row in collection_rows if clean(row.get("alias"))
    }
    servers = []
    for row in server_rows:
        name = clean(row.get("name"))
        if not name:
            continue
        alias = clean(row.get("collectionalias"))
        servers.append({
            "hostname": name,
            "collection": names.get(alias.casefold(), alias or "—"),
        })
    return {"ok": True, "brokerServers": servers}


def load_broker_sessions(request):
    broker = request["host"].strip()
    session_rows = wmi_query(
        broker, request, "root/cimv2",
        "SELECT ServerName, SessionID, UserName, DomainName, SessionState, CreateTime FROM Win32_SessionDirectorySession",
    )
    server_response = load_broker_servers(request)
    collection_by_host = {}
    for item in server_response["brokerServers"]:
        full_name = item["hostname"].casefold()
        short_name = full_name.split(".", 1)[0]
        collection_by_host[full_name] = item["collection"]
        collection_by_host[short_name] = item["collection"]
    session_hosts = sorted({clean(row.get("servername")) for row in session_rows if clean(row.get("servername"))})
    session_details = {}
    for session_host in session_hosts[:100]:
        try:
            host_request = dict(request)
            host_request["host"] = session_host
            detail_rows = load_sessions(host_request)["sessions"]
            for detail in detail_rows:
                session_details[(session_host.casefold(), int(detail["sessionID"]))] = detail
        except Exception:
            pass
    sessions = []
    for row in session_rows:
        host = clean(row.get("servername"))
        username = clean(row.get("username"))
        if not host or not username:
            continue
        try:
            session_id = int(row.get("sessionid"))
        except (TypeError, ValueError):
            continue
        state_value = int(row.get("sessionstate") or 0)
        collection = collection_by_host.get(host.casefold()) or collection_by_host.get(host.casefold().split(".", 1)[0]) or ""
        sessions.append({
            "sessionID": session_id,
            "username": username,
            "domain": clean(row.get("domainname")),
            "clientName": "",
            "clientAddress": "",
            "collection": collection,
            "host": host,
            "state": "active" if state_value == 0 else ("disconnected" if state_value == 1 else "unknown"),
            "logonTime": wmi_datetime(row.get("createtime")),
        })
        detail = session_details.get((host.casefold(), session_id))
        if detail is not None:
            sessions[-1]["clientName"] = clean(detail.get("clientName"))
            sessions[-1]["clientAddress"] = clean(detail.get("clientAddress"))
            sessions[-1]["logonTime"] = detail.get("logonTime") or sessions[-1]["logonTime"]
    return {"ok": True, "sessions": sessions}


def unlock_domain_account(request):
    from impacket.ldap.ldap import LDAPConnection, Scope

    host = request["host"].strip()
    domain = request.get("domain", "").strip()
    account = request.get("accountUsername", "").strip().split("\\")[-1]
    username = request.get("username", "").strip()
    password = request.get("password", "")
    if not host or not domain or not account or not username:
        raise ValueError("Укажите контроллер домена, домен, пользователя и учётные данные администратора.")

    connection = LDAPConnection(f"ldap://{host}")
    try:
        connection.login(username, password, domain)
        root = connection.search(
            searchBase="",
            scope=Scope("baseObject"),
            searchFilter="(objectClass=*)",
            attributes=["defaultNamingContext"],
        )
        def attribute_text(entry, attribute_name):
            for attribute in entry["attributes"]:
                if str(attribute["type"]).casefold() == attribute_name.casefold() and len(attribute["vals"]):
                    return clean(attribute["vals"][0].asOctets())
            return ""

        if not root:
            raise RuntimeError("Контроллер домена не вернул базовый DN Active Directory.")
        base_dn = attribute_text(root[0], "defaultNamingContext")
        if not base_dn:
            raise RuntimeError("Контроллер домена не вернул базовый DN Active Directory.")
        escaped = account.replace("\\", "\\5c").replace("*", "\\2a").replace("(", "\\28").replace(")", "\\29").replace("\x00", "\\00")
        matches = connection.search(
            searchBase=base_dn,
            scope=Scope("wholeSubtree"),
            searchFilter=f"(&(objectCategory=person)(objectClass=user)(sAMAccountName={escaped}))",
            attributes=["distinguishedName", "lockoutTime"],
            sizeLimit=2,
        )
        if len(matches) != 1:
            raise RuntimeError("Не удалось однозначно найти учётную запись в Active Directory.")
        dn = clean(matches[0]["objectName"])
        connection.modify(dn, {"lockoutTime": [(2, ["0"])]})
        return {"ok": True}
    finally:
        try:
            connection.close()
        except Exception:
            pass


def main():
    request = {}
    operation = None
    try:
        request = json.load(sys.stdin)
        operation = request.get("operation")
        if operation == "sessions":
            result = load_sessions(request)
        elif operation == "shadow":
            result = create_invitation(request)
        elif operation == "sendMessage":
            result = send_session_message(request)
        elif operation == "disconnect":
            result = disconnect_session(request)
        elif operation == "logoff":
            result = logoff_session(request)
        elif operation == "processes":
            result = list_session_processes(request)
        elif operation == "sessionDetails":
            result = get_session_details(request)
        elif operation == "loginHistory":
            result = load_login_history(request)
        elif operation == "serverInfo":
            result = load_server_info(request)
        elif operation == "brokerServers":
            result = load_broker_servers(request)
        elif operation == "brokerSessions":
            result = load_broker_sessions(request)
        elif operation == "unlockAccount":
            result = unlock_domain_account(request)
        else:
            raise ValueError("Неизвестная операция bridge.")
    except ImportError as error:
        if error.name == "impacket" or (error.name and error.name.startswith("impacket.")):
            result = {
                "ok": False,
                "error": "Не найдена библиотека Impacket. Установите зависимости по инструкции в README.",
            }
        else:
            result = {"ok": False, "error": f"Не удалось загрузить Python-зависимость: {error.name or error}."}
    except Exception as error:
        result = {"ok": False, "error": str(error) or error.__class__.__name__}
        if operation == "sendMessage":
            session_id = request.get("sessionID")
            result["diagnostic"] = {
                "operation": "sendMessage",
                "server": request.get("host", ""),
                "sessionID": session_id if isinstance(session_id, int) else None,
                "rpcMethod": "TermSrvSession.RpcShowMessageBox",
                "stage": str(error).split(":", 1)[0],
                "errorType": error.__class__.__name__,
            }
    emit(result)


if __name__ == "__main__":
    main()
