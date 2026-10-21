"""Cut Claude's streamed text into whole sentences.

Speech starts as soon as the FIRST sentence is complete, and every sentence goes
through the "safe" filter before it reaches text-to-speech, so we need sentences,
not raw token deltas.
"""

from __future__ import annotations

import re

# Sentence end: . ! ? … or the Arabic question mark ؟ (or a full stop ۔), optionally followed
# by closing quotes/brackets, then whitespace.
_END = re.compile(r"""([.!?…؟۔]+["'”»)\]]*)(\s+)""")
# Abbreviations that end with a dot but do not end a sentence (lower-case, without the dot)
_ABBREVIATIONS = {
    "dr",
    "mr",
    "mrs",
    "ms",
    "st",
    "e.g",
    "i.e",
    "etc",
    "vs",
    "m",
    "mme",
    "mlle",
    "av",
    "bd",
    "no",
    "n°",
}


class SentenceSplitter:
    def __init__(self) -> None:
        self._buffer = ""

    def feed(self, delta: str) -> list[str]:
        """Add streamed text; return the sentences that are now complete."""
        self._buffer += delta
        out: list[str] = []
        start = 0
        for match in _END.finditer(self._buffer):
            end = match.end(1)
            candidate = self._buffer[start:end].strip()
            if self._is_false_end(candidate):
                continue
            if candidate:
                out.append(candidate)
            start = match.end()
        self._buffer = self._buffer[start:]
        # A newline also ends a sentence (Claude sometimes uses one instead of a full stop)
        while "\n" in self._buffer:
            line, self._buffer = self._buffer.split("\n", 1)
            if line.strip():
                out.append(line.strip())
        return out

    def flush(self) -> list[str]:
        """End of stream: whatever is left is the last sentence."""
        rest = self._buffer.strip()
        self._buffer = ""
        return [rest] if rest else []

    @staticmethod
    def _is_false_end(candidate: str) -> bool:
        if not candidate.endswith("."):
            return False
        words = candidate[:-1].split()
        if not words:
            return False
        last = words[-1].lower()
        # "Dr." / "M." / "e.g." / a single letter initial / a number like "3." in "3.5" is handled by \s+
        return last in _ABBREVIATIONS or (len(last) == 1 and last.isalpha())


def split_all(text: str) -> list[str]:
    splitter = SentenceSplitter()
    return splitter.feed(text) + splitter.flush()
