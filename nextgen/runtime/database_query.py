"""Run one SQL statement through libpq inside the owned PostgreSQL container."""

import ctypes as c
import json
import sys
import time


def run(request):
    sql = request["sql"].encode("utf-8")
    read_only = request["readOnly"]
    export_snapshot = request.get("exportSnapshot") is True
    max_rows = request["maxRows"]
    started = time.monotonic()
    pq = c.CDLL("libpq.so.5")

    def bind(name, result, *arguments):
        function = getattr(pq, name)
        function.restype = result
        function.argtypes = arguments
        return function

    pointer, text, integer = c.c_void_p, c.c_char_p, c.c_int
    connect = bind("PQconnectdb", pointer, text)
    status = bind("PQstatus", integer, pointer)
    error = bind("PQerrorMessage", text, pointer)
    finish = bind("PQfinish", None, pointer)
    execute = bind("PQexec", pointer, pointer, text)
    send = bind("PQsendQueryParams", integer, pointer, text, integer, pointer, pointer, pointer, pointer, integer)
    single_row = bind("PQsetSingleRowMode", integer, pointer)
    next_result = bind("PQgetResult", pointer, pointer)
    result_status = bind("PQresultStatus", integer, pointer)
    result_error = bind("PQresultErrorField", text, pointer, integer)
    clear = bind("PQclear", None, pointer)
    fields = bind("PQnfields", integer, pointer)
    tuple_count = bind("PQntuples", integer, pointer)
    field_name = bind("PQfname", text, pointer, integer)
    field_value = bind("PQgetvalue", text, pointer, integer, integer)
    field_null = bind("PQgetisnull", integer, pointer, integer, integer)
    command = bind("PQcmdStatus", text, pointer)

    def decode(value):
        return value.decode("utf-8", errors="replace") if value else ""

    connection = connect(b"dbname=dune user=dune connect_timeout=5 client_encoding=UTF8")

    def control(statement):
        result = execute(connection, statement)
        if not result:
            raise ValueError(decode(error(connection)))
        try:
            if result_status(result) != 1:  # PGRES_COMMAND_OK
                raise ValueError(decode(result_error(result, ord("M"))))
        finally:
            clear(result)

    try:
        if not connection or status(connection) != 0:  # CONNECTION_OK
            raise ValueError("PostgreSQL did not accept the local database connection.")
        if export_snapshot:
            control(b"BEGIN ISOLATION LEVEL REPEATABLE READ READ WRITE")
            control(b"SET LOCAL lock_timeout = '3s'")
            control(b"SET LOCAL client_min_messages = warning")
        else:
            control(b"BEGIN READ ONLY" if read_only else b"BEGIN READ WRITE")
        control(f"SET LOCAL statement_timeout = {request['timeoutSec'] * 1000}".encode("ascii"))
        for key, field in (("offlineAccount", "account_id"), ("offlineCharacter", "id")):
            if key in request:
                character = int(request[key])
                if not 0 < character < 2**63 or read_only:
                    raise ValueError("The progression write needs a valid offline character.")
                control(b"SET LOCAL lock_timeout = '5s'")
                result = execute(connection, f"""SELECT 1 FROM dune.player_state
                    WHERE {field} = {character} AND online_status::text = 'Offline' FOR UPDATE""".encode("ascii"))
                if not result:
                    raise ValueError(decode(error(connection)))
                try:
                    if result_status(result) != 2:
                        raise ValueError(decode(result_error(result, ord("M"))))
                    if tuple_count(result) != 1:
                        raise ValueError("The matching character must be offline before changing progression.")
                finally:
                    clear(result)
        # The extended protocol accepts a single SQL statement and never interprets psql commands.
        if not send(connection, sql, 0, None, None, None, None, 0) or not single_row(connection):
            raise ValueError(decode(error(connection)))

        columns, rows = [], []
        remaining_bytes = 4 * 1024 * 1024
        truncated, message = False, ""
        while result := next_result(connection):
            try:
                kind = result_status(result)
                if kind in (2, 9):  # PGRES_TUPLES_OK, PGRES_SINGLE_TUPLE
                    if not columns:
                        columns = [decode(field_name(result, i)) for i in range(fields(result))]
                        remaining_bytes -= len(json.dumps(columns))
                    if kind == 9 and not truncated:
                        if len(rows) >= max_rows:
                            truncated = True
                        else:
                            row = [None if field_null(result, 0, i) else decode(field_value(result, 0, i))
                                   for i in range(len(columns))]
                            remaining_bytes -= len(json.dumps(row)) + 2
                            if remaining_bytes >= 0:
                                rows.append(row)
                            else:
                                truncated = True
                elif kind == 1:
                    message = decode(command(result))
                elif kind in (3, 4, 8):  # COPY OUT, COPY IN, COPY BOTH
                    raise ValueError("Use SELECT or a SQL write statement instead of COPY streaming.")
                else:
                    raise ValueError(decode(result_error(result, ord("M"))) or "PostgreSQL rejected the statement.")
            finally:
                clear(result)
        if request.get("grantReceipt") or request.get("blueprintReceipt"):
            names = ["blueprint_id", "item_id"] if request.get("blueprintReceipt") else ["added"]
            setting = "dst.blueprint_import_receipt" if request.get("blueprintReceipt") else "dst.reviewed_grant_added"
            result = execute(connection, f"SELECT current_setting('{setting}', true)".encode("ascii"))
            if not result:
                raise ValueError(decode(error(connection)))
            try:
                if result_status(result) != 2 or tuple_count(result) != 1:
                    raise ValueError("The database write receipt is unavailable.")
                receipt = decode(field_value(result, 0, 0)).split(":")
                minimum = 1 if request.get("blueprintReceipt") else 0
                if len(receipt) != len(names) or any(
                        len(value) > 19 or not value.isascii() or not value.isdecimal() or not minimum <= int(value) < 2**63
                        for value in receipt):
                    raise ValueError("The database write did not provide a valid receipt.")
                columns, rows = names, [receipt]
            finally:
                clear(result)
        fill_count = request.get("verifiedFillCount")
        if fill_count is not None:
            if (truncated or len(rows) != 1 or "total" not in columns or "verified_n" not in columns
                    or rows[0][columns.index("total")] != str(fill_count)
                    or rows[0][columns.index("verified_n")] != str(fill_count)):
                raise ValueError("Base cisterns changed or did not reach the expected capacity. The fill was rolled back.")
        control(b"ROLLBACK" if read_only or export_snapshot else b"COMMIT")
        return {"ok": True, "columns": columns, "rows": rows, "rowCount": len(rows),
                "truncated": truncated, "message": message, "maxRows": max_rows,
                "readOnly": read_only, "durationMs": round((time.monotonic() - started) * 1000)}
    except ValueError as exc:
        return {"ok": False, "error": str(exc).strip() or "PostgreSQL rejected the statement.",
                "readOnly": read_only, "durationMs": round((time.monotonic() - started) * 1000)}
    finally:
        if connection:
            finish(connection)


if __name__ == "__main__":
    print(json.dumps(run(json.load(sys.stdin))))
