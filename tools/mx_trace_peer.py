#!/usr/bin/env python3
r"""Windows helper for the MxGram cold-delete A/B trace.

Runs a second Telegram user account via Telethon and accepts simple commands:

    send A | send B | send both
    delete A | delete B | delete both
    status
    help
    quit

It prints only operation status ("sent A", "deleted B", ...), never message
text, phone numbers, usernames, chat IDs or message IDs. The default message
texts are technical markers; override with --text-a / --text-b if needed.

Setup (PowerShell):
    pip install telethon
    $env:TG_API_ID = "..."
    $env:TG_API_HASH = "..."
    python tools\mx_trace_peer.py --peer @your_test_peer --session tools\mx_trace_peer

The first run asks Telegram for the login code. Keep the .session file private
and delete it after the test (it contains Telegram authorization).
"""
from __future__ import annotations

import argparse
import asyncio
import getpass
import logging
import os
import sys
from dataclasses import dataclass, field
from typing import Any, Awaitable, Callable, Optional


DEFAULT_TEXT_A = "MxTrace-A"
DEFAULT_TEXT_B = "MxTrace-B"


def parse_command(line: str) -> tuple[str, Optional[str]]:
    """Parse one interactive command without touching Telegram."""
    parts = line.strip().split()
    if not parts:
        return ("noop", None)
    cmd = parts[0].lower()
    if cmd in ("quit", "exit", "q"):
        return ("quit", None)
    if cmd in ("help", "?"):
        return ("help", None)
    if cmd == "status":
        return ("status", None)
    if cmd in ("send", "delete"):
        if len(parts) != 2:
            raise ValueError(f"usage: {cmd} A|B|both")
        target = parts[1].upper()
        if target not in ("A", "B", "BOTH"):
            raise ValueError(f"unknown target {parts[1]!r}; use A, B or both")
        return (cmd, target)
    raise ValueError(f"unknown command {parts[0]!r}; type help")


@dataclass
class TraceState:
    """Testable command state; Telegram I/O is injected as callbacks."""

    text_a: str = DEFAULT_TEXT_A
    text_b: str = DEFAULT_TEXT_B
    sent: dict[str, Any] = field(default_factory=dict)
    deleted: dict[str, bool] = field(default_factory=dict)
    _send_fn: Optional[Callable[[str], Awaitable[Any]]] = None
    _delete_fn: Optional[Callable[[list[Any]], Awaitable[None]]] = None

    def _roles(self, target: str) -> list[str]:
        return ["A", "B"] if target == "BOTH" else [target]

    def _text(self, role: str) -> str:
        return self.text_a if role == "A" else self.text_b

    async def execute(self, action: str, target: Optional[str]) -> None:
        if action == "noop":
            return
        if action == "help":
            print("commands: send A|B|both | delete A|B|both | status | quit")
            return
        if action == "status":
            for role in ("A", "B"):
                if role not in self.sent:
                    print(f"{role}: not-sent")
                else:
                    print(f"{role}: {'deleted' if self.deleted.get(role) else 'sent'}")
            return
        if action == "quit":
            return
        if target is None:
            raise ValueError("missing target")
        roles = self._roles(target)
        if action == "send":
            for role in roles:
                if role in self.sent:
                    print(f"{role}: already-sent")
                    continue
                if self._send_fn is None:
                    raise RuntimeError("send callback is not configured")
                message = await self._send_fn(self._text(role))
                self.sent[role] = message
                self.deleted[role] = False
                print(f"sent {role}")
            return
        if action == "delete":
            pending: list[tuple[str, Any]] = []
            for role in roles:
                if role not in self.sent:
                    print(f"{role}: not-sent")
                    continue
                if self.deleted.get(role):
                    print(f"{role}: already-deleted")
                    continue
                pending.append((role, self.sent[role]))
            if not pending:
                return
            if self._delete_fn is None:
                raise RuntimeError("delete callback is not configured")
            await self._delete_fn([message for _, message in pending])
            for role, _ in pending:
                self.deleted[role] = True
                print(f"deleted {role} for everyone")
            return
        raise ValueError(f"unsupported action {action!r}")


async def run_interactive(state: TraceState) -> None:
    while True:
        try:
            line = await asyncio.to_thread(input, "mx-trace> ")
        except (EOFError, KeyboardInterrupt):
            return
        try:
            action, target = parse_command(line)
        except ValueError as exc:
            print(f"error: {exc}")
            continue
        if action == "quit":
            return
        try:
            await state.execute(action, target)
        except Exception as exc:  # noqa: BLE001 - keep helper alive for retry
            print(f"error: {exc}")


async def run_telethon(args: argparse.Namespace) -> None:
    try:
        from telethon import TelegramClient
    except ImportError as exc:
        raise SystemExit("Telethon is not installed. Run: pip install telethon") from exc

    api_id_raw = args.api_id or os.environ.get("TG_API_ID")
    api_hash = args.api_hash or os.environ.get("TG_API_HASH")
    if not api_id_raw or not api_hash:
        raise SystemExit("Set TG_API_ID and TG_API_HASH (or pass --api-id/--api-hash).")
    api_id = int(api_id_raw)

    # Never let Telethon print chat/message metadata by default.
    logging.getLogger("telethon").setLevel(logging.WARNING)

    client = TelegramClient(args.session, api_id, api_hash)
    phone = args.phone or os.environ.get("TG_PHONE")
    if phone:
        await client.start(phone=phone)
    else:
        await client.start(phone=lambda: getpass.getpass("Telegram phone (international): "))
    try:
        entity = await client.get_entity(args.peer)

        async def send_text(text: str) -> Any:
            return await client.send_message(entity, text)

        async def delete_messages(messages: list[Any]) -> None:
            ids = [message.id for message in messages]
            await client.delete_messages(entity, ids, revoke=True)

        state = TraceState(text_a=args.text_a, text_b=args.text_b,
                           _send_fn=send_text, _delete_fn=delete_messages)
        print("connected; type help for commands")
        await run_interactive(state)
    finally:
        await client.disconnect()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="MxGram A/B cold-delete Telegram helper")
    parser.add_argument("--peer", required=True,
                        help="Target chat (e.g. @username, phone, or chat id)")
    parser.add_argument("--session", default="tools/mx_trace_peer",
                        help="Telethon session path (keep private; delete after test)")
    parser.add_argument("--api-id", default=None, help="Telegram API ID (or TG_API_ID)")
    parser.add_argument("--api-hash", default=None, help="Telegram API hash (or TG_API_HASH)")
    parser.add_argument("--phone", default=None, help="Phone for first login (or TG_PHONE)")
    parser.add_argument("--text-a", default=DEFAULT_TEXT_A, help="Message A technical marker")
    parser.add_argument("--text-b", default=DEFAULT_TEXT_B, help="Message B technical marker")
    return parser


def main(argv: Optional[list[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        asyncio.run(run_telethon(args))
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
