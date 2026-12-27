#!/usr/bin/env python3
"""Generates a Sparkle 2 appcast.xml for a GitHub Release archive."""

import argparse
from email.utils import formatdate
import os
from xml.sax.saxutils import escape


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate Sparkle 2 appcast.xml")
    parser.add_argument("--version", required=True, help="Short version string (e.g. 0.1.0)")
    parser.add_argument("--build", required=True, help="Numeric bundle version (e.g. 1)")
    parser.add_argument("--download-url", required=True, help="Direct HTTPS URL to the release zip")
    parser.add_argument("--archive-path", required=True, help="Path to the release zip on disk")
    parser.add_argument("--ed-signature", required=True, help="Base64 Ed25519 signature of archive")
    parser.add_argument("--min-macos", default="14.0", help="Minimum macOS version")
    parser.add_argument("--release-notes-url", default="", help="Optional release notes URL")
    parser.add_argument("--output", required=True, help="Output path for appcast.xml")
    args = parser.parse_args()

    length = os.path.getsize(args.archive_path)
    pub_date = formatdate(usegmt=True)
    notes_tag = ""
    if args.release_notes_url:
        notes_tag = f"\n      <sparkle:releaseNotesLink>{escape(args.release_notes_url)}</sparkle:releaseNotesLink>"

    xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>IPP OIDC Updates</title>
    <link>https://github.com/CarsonF/ipp-oidc-macos</link>
    <description>Updates for IPP OIDC on macOS.</description>
    <language>en</language>
    <item>
      <title>Version {escape(args.version)}</title>
      <pubDate>{escape(pub_date)}</pubDate>{notes_tag}
      <sparkle:version>{escape(args.build)}</sparkle:version>
      <sparkle:shortVersionString>{escape(args.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(args.min_macos)}</sparkle:minimumSystemVersion>
      <enclosure
        url="{escape(args.download_url)}"
        length="{length}"
        type="application/octet-stream"
        sparkle:edSignature="{escape(args.ed_signature)}" />
    </item>
  </channel>
</rss>
"""
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as fh:
        fh.write(xml)


if __name__ == "__main__":
    main()
