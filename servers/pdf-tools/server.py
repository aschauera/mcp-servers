from __future__ import annotations

import re
import tempfile
from pathlib import Path
from typing import Dict, List

from fastmcp import FastMCP
from pypdf import PdfReader, PdfWriter

mcp = FastMCP("pdf-tool-mcp")
TEXT_INDEX: Dict[str, List[str]] = {}


def _resolve_pdf(pdf_path: str) -> Path:
    path = Path(pdf_path).expanduser()
    if not path.is_absolute():
        path = Path.cwd() / path
    if not path.exists():
        raise FileNotFoundError(f"PDF file not found: {path}")
    if path.suffix.lower() != ".pdf":
        raise ValueError(f"Expected a PDF file, got: {path}")
    return path


@mcp.tool
def extract_text(pdf_path: str) -> str:
    """Extract full text from a PDF and cache it for search."""
    path = _resolve_pdf(pdf_path)
    reader = PdfReader(str(path))
    pages = []
    for index, page in enumerate(reader.pages, start=1):
        text = page.extract_text() or ""
        pages.append(f"[Page {index}]\n{text}")
    extracted = "\n\n".join(pages).strip()
    TEXT_INDEX[str(path)] = pages
    return extracted


@mcp.tool
def split_pdf(pdf_path: str, output_dir: str | None = None, pages_per_chunk: int = 1) -> List[str]:
    """Split a PDF into chunked files using the requested page count per chunk."""
    if pages_per_chunk < 1:
        raise ValueError("pages_per_chunk must be >= 1")

    path = _resolve_pdf(pdf_path)
    reader = PdfReader(str(path))
    output = Path(output_dir).expanduser() if output_dir else Path(tempfile.mkdtemp(prefix="pdf-tool-split-"))
    output.mkdir(parents=True, exist_ok=True)

    chunk_paths: List[str] = []
    chunk_index = 1
    for start in range(0, len(reader.pages), pages_per_chunk):
        writer = PdfWriter()
        chunk_pages = reader.pages[start:start + pages_per_chunk]
        for page in chunk_pages:
            writer.add_page(page)
        chunk_path = output / f"{path.stem}_chunk_{chunk_index:03d}.pdf"
        with chunk_path.open("wb") as handle:
            writer.write(handle)
        chunk_paths.append(str(chunk_path))
        chunk_index += 1

    return chunk_paths


@mcp.tool
def merge_pdfs(pdf_paths: List[str], output_path: str | None = None) -> str:
    """Merge multiple PDFs into a single PDF file."""
    if not pdf_paths:
        raise ValueError("At least one PDF path is required")

    writer = PdfWriter()
    for pdf_path in pdf_paths:
        path = _resolve_pdf(pdf_path)
        reader = PdfReader(str(path))
        for page in reader.pages:
            writer.add_page(page)

    target = Path(output_path).expanduser() if output_path else Path(tempfile.mkdtemp(prefix="pdf-tool-merge-")) / "merged.pdf"
    target.parent.mkdir(parents=True, exist_ok=True)
    with target.open("wb") as handle:
        writer.write(handle)

    return str(target)


@mcp.tool
def search_text(pdf_path: str, query: str) -> List[dict]:
    """Search extracted text from a PDF."""
    pages = TEXT_INDEX.get(str(_resolve_pdf(pdf_path)))
    if pages is None:
        pages = [f"[Page {index}]\n{text}" for index, text in enumerate([page.extract_text() or "" for page in PdfReader(str(_resolve_pdf(pdf_path))).pages], start=1)]
        TEXT_INDEX[str(_resolve_pdf(pdf_path))] = pages

    text = "\n\n".join(pages)
    matches = []
    pattern = re.compile(re.escape(query), re.IGNORECASE)
    for match in pattern.finditer(text):
        start = max(0, match.start() - 48)
        end = min(len(text), match.end() + 48)
        snippet = text[start:end].replace("\n", " ").strip()
        matches.append({
            "query": query,
            "start": match.start(),
            "end": match.end(),
            "snippet": snippet,
        })
    return matches


if __name__ == "__main__":
    mcp.run(transport="streamable-http", stateless_http=True)
