"""Slash commands for the chat input: the single list behind routing, help and ``GET /api/commands``.

A command names its tool directly, so it skips the keyword routing in
``graph.classify``. Only a message that starts with ``/`` is a command.
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from . import jobs
from .lookups import JOB_ID_PREFIX, SHIPMENT_ID

HELP_ROUTE = "help"
_COMMAND = re.compile(r"/(\S*)\s*(.*)", re.S)
_REPORT_DAYS = re.compile(r"(\d{1,2})(?:\s*(?:ngày|days?))?", re.I)


@dataclass(frozen=True)
class SlashCommand:
    name: str
    description: str
    route: str  # "write", "help" or a graph.READERS key
    args_hint: str = ""
    job_type: str | None = None

    @property
    def usage(self) -> str:
        return f"/{self.name} {self.args_hint}".rstrip()


COMMANDS: tuple[SlashCommand, ...] = (
    SlashCommand("san-pham", "Tra sản phẩm, giá và tồn kho", "products", "[mã, tên hoặc hết hàng]"),
    SlashCommand("van-don", "Tra trạng thái vận đơn", "shipments", "[mã SHP-...]"),
    SlashCommand("bao-cao", "Xem kết quả báo cáo của bạn", "reports", "[id báo cáo]"),
    SlashCommand("job", "Xem các job gần đây của bạn", "jobs"),
    SlashCommand("tao-bao-cao", "Tạo báo cáo mới", "write", "[số ngày 1-90]", "generate_report"),
    SlashCommand("dong-bo-san-pham", "Đồng bộ danh mục sản phẩm", "write", job_type="catalog_sync"),
    SlashCommand("dong-bo-van-don", "Đồng bộ dữ liệu vận đơn", "write", job_type="tracking_ingest"),
    SlashCommand("tro-giup", "Xem các lệnh có thể dùng", HELP_ROUTE),
)
_BY_NAME = {c.name: c for c in COMMANDS}


@dataclass(frozen=True)
class Invocation:
    command: SlashCommand | None  # None: unknown name
    args: str = ""

    @property
    def report_days(self) -> int | None:
        """Requested period (7 when omitted), or None when the argument is not 1-90 days."""
        if not self.args:
            return 7
        match = _REPORT_DAYS.fullmatch(self.args)
        days = int(match.group(1)) if match else 0
        return days if 1 <= days <= 90 else None

    @property
    def valid(self) -> bool:
        if self.command is None:
            return False
        if not self.args:
            return True
        if self.command.name == "van-don":
            return bool(SHIPMENT_ID.search(self.args))
        if self.command.name == "bao-cao":
            return bool(JOB_ID_PREFIX.search(self.args))
        if self.command.name == "tao-bao-cao":
            return self.report_days is not None
        return True

    @property
    def route(self) -> str:
        return self.command.route if self.command and self.valid else HELP_ROUTE


def parse_command(text: str) -> Invocation | None:
    match = _COMMAND.fullmatch(text.strip())
    if match is None:
        return None
    return Invocation(_BY_NAME.get(match.group(1).lower()), match.group(2).strip())


def available() -> list[SlashCommand]:
    """Commands usable here: job commands need their consumer to be enabled."""
    return [c for c in COMMANDS if c.job_type is None or jobs.is_enabled(c.job_type)]


def help_text(text: str) -> str:
    invocation = parse_command(text)
    if invocation and invocation.command and not invocation.valid:
        return f"Tham số không hợp lệ. Cách dùng: {invocation.command.usage}"
    lines = [f"- {c.usage}: {c.description}" for c in available()]
    heading = "Các lệnh có thể dùng:"
    if invocation and invocation.command is None:
        heading = "Không có lệnh này. " + heading
    return "\n".join([heading, *lines])
