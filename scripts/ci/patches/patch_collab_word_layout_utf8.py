#!/usr/bin/env python3
"""Re-apply scripts/tool/patch_collab_word_layout.sh with explicit UTF-8 I/O.

The upstream shell script lets Python use the locale encoding (CP936 on Chinese
Windows), which re-writes the Rust source as GBK and breaks rustc's UTF-8 source
requirement. Same transformation, explicit encoding.
"""
from __future__ import annotations

import sys
from pathlib import Path

p = Path(sys.argv[1])
t = p.read_text(encoding="utf-8")
if all(marker in t for marker in ("Word = 9", "Excel = 10", "Slides = 11", "Pdf = 12")):
    print("already patched:", p)
    raise SystemExit(0)

old = """pub enum ViewLayout {
  Document = 0,
  Grid = 1,
  Board = 2,
  Calendar = 3,
  Chat = 4,
}"""
if "Word = 9" in t:
    old = """pub enum ViewLayout {
  Document = 0,
  Grid = 1,
  Board = 2,
  Calendar = 3,
  Chat = 4,
  Word = 9,
}"""
new = """pub enum ViewLayout {
  Document = 0,
  Grid = 1,
  Board = 2,
  Calendar = 3,
  Chat = 4,
  Word = 9,
  Excel = 10,
  Slides = 11,
  Pdf = 12,
}"""
if old not in t:
    raise SystemExit(f"enum block not found in {p}")
t = t.replace(old, new, 1)

if "10 => Ok(ViewLayout::Excel)" not in t:
    t = t.replace(
        """      4 => Ok(ViewLayout::Chat),
      9 => Ok(ViewLayout::Word),
      _ => bail!("Unknown layout {}", value),""",
        """      4 => Ok(ViewLayout::Chat),
      9 => Ok(ViewLayout::Word),
      10 => Ok(ViewLayout::Excel),
      11 => Ok(ViewLayout::Slides),
      12 => Ok(ViewLayout::Pdf),
      _ => bail!("Unknown layout {}", value),""",
        1,
    )
    t = t.replace(
        """      4 => Ok(ViewLayout::Chat),
      _ => bail!("Unknown layout {}", value),""",
        """      4 => Ok(ViewLayout::Chat),
      9 => Ok(ViewLayout::Word),
      10 => Ok(ViewLayout::Excel),
      11 => Ok(ViewLayout::Slides),
      12 => Ok(ViewLayout::Pdf),
      _ => bail!("Unknown layout {}", value),""",
        1,
    )

if "fn is_office_blob" not in t:
    t = t.replace(
        """  pub fn is_database(&self) -> bool {
    matches!(
      self,
      ViewLayout::Grid | ViewLayout::Board | ViewLayout::Calendar
    )
  }
}""",
        """  pub fn is_database(&self) -> bool {
    matches!(
      self,
      ViewLayout::Grid | ViewLayout::Board | ViewLayout::Calendar
    )
  }

  /// Local office blobs. Not Document CRDT. Values 9-12.
  pub fn is_office_blob(&self) -> bool {
    matches!(
      self,
      ViewLayout::Word | ViewLayout::Excel | ViewLayout::Slides | ViewLayout::Pdf
    )
  }
}""",
        1,
    )

p.write_text(t, encoding="utf-8")
print("patched", p)
