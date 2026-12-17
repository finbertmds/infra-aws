from __future__ import annotations

from ..config import Settings
from .base import ChatMessage, ChatModel


def build_chat_model(settings: Settings) -> ChatModel:
    provider = settings.llm_provider.lower()
    if provider == "fake":
        from .fake import FakeChatModel

        return FakeChatModel(delay=0.01 if settings.environment == "local" else 0.0)
    if provider == "bedrock":
        from .bedrock import BedrockChatModel

        return BedrockChatModel(
            settings.bedrock_model_id, settings.bedrock_region or settings.aws_region, settings.llm_max_tokens
        )
    if provider == "openai":
        from .openai_compat import OpenAICompatChatModel

        return OpenAICompatChatModel(
            settings.openai_base_url, settings.openai_api_key, settings.openai_model, settings.llm_max_tokens
        )
    raise RuntimeError(f"unknown LLM_PROVIDER {settings.llm_provider!r}")


__all__ = ["ChatMessage", "ChatModel", "build_chat_model"]
