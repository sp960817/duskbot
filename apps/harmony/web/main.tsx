import "../../../electron/legacy-names.mjs";
import { mountMobile } from "@/mobile/boot";
import { harmonyPlatform } from "./platform";

mountMobile(harmonyPlatform());
