#!/usr/bin/env python3
"""Run the mock burst through Composer and the disposable loopback Host fixture.

Precondition: install the Debug candidate on a dedicated, booted iPhone
simulator and add the Host started by scripts/isolated-herdr-backend.py.
Leave its one reported Agent visible in the Agents list with no draft
attachments and the app appearance set to System. Requires idb and Xcode.
The probe stages images to the fixture only; it never presses Send.
"""

import argparse
import json
from pathlib import Path
import re
import subprocess
import time

BUNDLE = "dev.bybee.heeler"
SHORTCUT = "composer.takePhotos"
SHUTTER = "camera.shutter"
REVIEW = "camera.review"
ADD = "camera.add"
REMOVE = "composer.image-pill.remove"
RETRY = "composer.image-pill.retry"
FAILURE = "composer.image-strip.failure"


def elements_with_id(tree, identifier):
    return [item for item in tree if item.get("AXUniqueId") == identifier]


def enabled(items):
    return [item for item in items if item.get("enabled")]


def exactly_one(items, description):
    if len(items) != 1:
        raise RuntimeError(f"Expected one {description}, found {len(items)}")
    return items[0]


def visible_agent(tree, label):
    matches = enabled([item for item in tree
                       if label.casefold() in (item.get("AXLabel") or "").casefold()])
    if len(matches) > 1:
        buttons = [item for item in matches if item.get("type") == "Button"]
        if buttons:
            return buttons
    return matches


def count_matches(tree, identifier, count):
    matches = elements_with_id(tree, identifier)
    return len(matches) == 1 and re.match(
        rf"^{count}\b", str(matches[0].get("AXValue") or "")) is not None


def phased_images(tree):
    images = elements_with_id(tree, REMOVE)
    labels = sorted(str(item.get("AXLabel") or "") for item in images)
    ready = labels == ["Remove Image 1", "Remove Image 2"] and not any(
        elements_with_id(tree, key) for key in (RETRY, FAILURE))
    return images if ready else []


class Probe:
    def __init__(self, udid, output):
        self.udid = udid
        self.output = output

    def simctl(self, *arguments):
        subprocess.run(["xcrun", "simctl", *arguments], check=True, timeout=30)

    def ui(self, *arguments):
        return subprocess.check_output(
            ["idb", "ui", *arguments, "--udid", self.udid], text=True, timeout=20)

    def snapshot(self):
        return json.loads(self.ui("describe-all"))

    def wait(self, check, description):
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            tree = self.snapshot()
            if check(tree):
                return tree
            time.sleep(0.2)
        (self.output / "camera-probe-last-tree.json").write_text(json.dumps(tree, indent=2) + "\n")
        raise RuntimeError(f"Timed out waiting for {description}")

    def tap(self, item):
        frame = item["frame"]
        x_position = round(frame["x"] + frame["width"] / 2)
        y_position = round(frame["y"] + frame["height"] / 2)
        self.ui("tap", str(x_position), str(y_position))

    def tap_id(self, identifier):
        tree = self.wait(
            lambda tree: enabled(elements_with_id(tree, identifier)), f"enabled {identifier}")
        self.tap(exactly_one(enabled(elements_with_id(tree, identifier)), identifier))

    def screenshot(self, appearance, surface):
        time.sleep(0.35)  # Let the cover transition and thumbnails settle.
        self.simctl("io", self.udid, "screenshot", str(self.output / f"{appearance}-{surface}.png"))

    def run(self, appearance, agent_label):
        self.simctl("ui", self.udid, "appearance", appearance)
        self.simctl("launch", "--terminate-running-process", self.udid, BUNDLE,
                    "--mock-camera", "-AppleLanguages", "(en)", "-AppleLocale", "en_US")
        tree = self.wait(
            lambda tree: enabled(elements_with_id(tree, SHORTCUT)) or visible_agent(tree, agent_label),
            f"fixture Agent labelled {agent_label!r} or its Composer")
        # Restored iPhone scene state may already be at the same Agent detail.
        if not enabled(elements_with_id(tree, SHORTCUT)):
            self.tap(exactly_one(visible_agent(tree, agent_label), f"fixture Agent {agent_label!r}"))
        tree = self.wait(
            lambda tree: enabled(elements_with_id(tree, SHORTCUT)), "Composer camera shortcut")
        if elements_with_id(tree, REMOVE):
            raise RuntimeError("The fixture Agent already has attachments; start with an empty draft")
        self.tap(exactly_one(enabled(elements_with_id(tree, SHORTCUT)), SHORTCUT))

        tree = self.wait(
            lambda tree: enabled(elements_with_id(tree, SHUTTER)), "mock camera shutter")
        if exactly_one(elements_with_id(tree, ADD), ADD).get("enabled"):
            raise RuntimeError("Add must be disabled for an empty burst")
        for number in range(1, 4):
            self.tap_id(SHUTTER)
            self.wait(lambda tree: count_matches(tree, REVIEW, number), f"{number} photos in the burst")
        self.screenshot(appearance, "viewfinder")

        self.tap_id(REVIEW)
        self.wait(lambda tree: all(elements_with_id(tree, f"camera.delete.{number}")
                                   for number in range(1, 4)), "three photos in review")
        self.screenshot(appearance, "review")
        self.tap_id("camera.delete.2")
        self.wait(lambda tree: not elements_with_id(tree, "camera.delete.2")
                  and all(elements_with_id(tree, f"camera.delete.{number}") for number in (1, 3))
                  and count_matches(tree, ADD, 2), "photos 1 and 3 in review and Add (2)")
        self.tap_id(ADD)

        tree = self.wait(lambda tree: not elements_with_id(tree, ADD) and phased_images(tree),
                         "two successfully staged Composer images")
        self.screenshot(appearance, "composer")
        # Remove only the two fixture attachments this run staged, so the dark
        # run starts from the same state as the light one.
        self.tap(phased_images(tree)[-1])
        tree = self.wait(lambda tree: len(elements_with_id(tree, REMOVE)) == 1, "one remaining image")
        self.tap(exactly_one(elements_with_id(tree, REMOVE), "remaining image"))
        self.wait(lambda tree: not elements_with_id(tree, REMOVE), "clean fixture draft")
        print(f"PASS {appearance}: three shots, middle deleted, two staged images")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--udid", required=True, help="Dedicated booted iPhone Simulator UUID")
    parser.add_argument("--agent-label", required=True, help="Unique visible fixture Agent row label or substring")
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    probe = Probe(args.udid, args.output_dir)
    for appearance in ("light", "dark"):
        probe.run(appearance, args.agent_label)


if __name__ == "__main__":
    main()
