#!/usr/bin/env node
/**
 * Runs the iOS unit tests on an installed iPhone simulator.
 *
 * Picks the newest available iOS runtime the package supports, so no specific device model is required.
 * Exits with an error when no usable simulator is installed.
 */

import { execFileSync, spawnSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const SCHEME = "CapgoCapacitorBluetoothLowEnergy";
// Keep in sync with the iOS platform version in Package.swift.
const MINIMUM_IOS_MAJOR = 16;

export function pickSimulator(devicesByRuntime) {
  const candidates = [];
  for (const [runtime, devices] of Object.entries(devicesByRuntime)) {
    const version = runtime.match(/\.iOS-(\d+)-(\d+)/);
    if (!version || Number(version[1]) < MINIMUM_IOS_MAJOR) continue;
    const device = devices.find(({ isAvailable, name }) => isAvailable && name.startsWith("iPhone"));
    if (device) candidates.push({ ...device, major: Number(version[1]), minor: Number(version[2]) });
  }
  candidates.sort((a, b) => b.major - a.major || b.minor - a.minor);
  return candidates[0];
}

function main() {
  const output = execFileSync("xcrun", ["simctl", "list", "devices", "available", "--json"], { encoding: "utf8" });
  const simulator = pickSimulator(JSON.parse(output).devices);
  if (!simulator) {
    console.error(`No available iPhone simulator with iOS ${MINIMUM_IOS_MAJOR} or later found. Install one via Xcode.`);
    return 1;
  }
  console.log(`Testing on ${simulator.name}, iOS ${simulator.major}.${simulator.minor} (${simulator.udid})`);
  const result = spawnSync(
    "xcodebuild",
    ["-scheme", SCHEME, "-destination", `platform=iOS Simulator,id=${simulator.udid}`, "test"],
    { stdio: "inherit" },
  );
  if (result.error) throw result.error;
  return result.status ?? 1;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.exitCode = main();
}
