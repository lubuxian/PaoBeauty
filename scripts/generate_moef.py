#!/usr/bin/env python3
"""Generate and validate the PaoBeauty (虚空光脸) Final Cut Pro .moef template.

No Apple Motion GUI is required. Completely omits redundant Rig header rows so
Final Cut Pro displays only the 25 clean functional parameters directly.
"""
from __future__ import annotations

import argparse
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
PLUGIN_PLIST = ROOT / "PaoBeauty/Plugin/Info.plist"
EFFECT_NAME = "PaoBeauty"
TEMPLATE_DIR = ROOT / "Templates" / EFFECT_NAME
MOEF_PATH = TEMPLATE_DIR / f"{EFFECT_NAME}.moef"
DROP_ZONE_SRC = Path(
    "/Applications/Final Cut Pro.app/Contents/PlugIns/MediaProviders/"
    "MotionEffect.fxp/Contents/Resources/Templates.localized/Transitions.localized/"
    "Stylized.localized/Comic Book.localized/Pan Lower Right.localized/Media/Drop Zone.tiff"
)

PLUGIN_UUID = "E7B34D92-81F5-4A6C-9D20-3F6E1C85A4B8"
PLUGIN_VERSION = "1.0.1"

MOEF_XML = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE ozxmlscene>
<ozml version="5.13">
\t<displayversion>5.6.7</displayversion>
\t<factory id="1" uuid="46c844a813d311d8a438000a95af9f7e">
\t\t<description>Channel</description>
\t\t<manufacturer>Apple</manufacturer>
\t\t<version>1</version>
\t</factory>
\t<factory id="2" uuid="65cb4dc9d4504fa281921f5f751fba06">
\t\t<description>Widget</description>
\t\t<manufacturer>Apple</manufacturer>
\t\t<version>1</version>
\t</factory>
\t<factory id="3" uuid="66fc0d6af6a911d6a7a7000393670732">
\t\t<description>Image</description>
\t\t<manufacturer>Apple</manufacturer>
\t\t<version>1</version>
\t</factory>
\t<factory id="4" uuid="7d468273c013498e9806a0d7bc32fddf">
\t\t<description>Project</description>
\t\t<manufacturer>Apple</manufacturer>
\t\t<version>1</version>
\t</factory>
\t<factory id="5" uuid="dbca752470fd11d7980100039389b702">
\t\t<description>Channel</description>
\t\t<manufacturer>Apple</manufacturer>
\t\t<version>1</version>
\t</factory>
\t<factory id="6" uuid="deca4859b16011d7a12d0003936f6f92">
\t\t<description>ProPlugin Filter</description>
\t\t<manufacturer>Apple</manufacturer>
\t\t<version>1</version>
\t</factory>
\t<template>
\t\t<flags>1</flags>
\t</template>
\t<build />
\t<description>虚空光脸 · PaoBeauty (MIT)</description>
\t<scene>
\t\t<sceneSettings>
\t\t\t<width>1920</width>
\t\t\t<height>1080</height>
\t\t\t<duration>300</duration>
\t\t\t<shouldOverrideFCDuration>0</shouldOverrideFCDuration>
\t\t\t<frameRate>30</frameRate>
\t\t\t<NTSC>0</NTSC>
\t\t\t<pixelAspectRatio>1</pixelAspectRatio>
\t\t\t<workingGamut>0</workingGamut>
\t\t\t<viewGamut>-1</viewGamut>
\t\t\t<optimizeForDisplay>0</optimizeForDisplay>
\t\t\t<backgroundColor red="0" green="0" blue="0" alpha="1" />
\t\t\t<audioChannels>2</audioChannels>
\t\t\t<audioBitsPerSample>32</audioBitsPerSample>
\t\t\t<fieldRenderingMode>0</fieldRenderingMode>
\t\t\t<motionBlurSamples>8</motionBlurSamples>
\t\t\t<motionBlurDuration>1</motionBlurDuration>
\t\t\t<sharpScaling>0</sharpScaling>
\t\t\t<startTimecode>0</startTimecode>
\t\t\t<presetPath />
\t\t\t<backgroundMode>0</backgroundMode>
\t\t\t<reflectionRecursionLimit>2</reflectionRecursionLimit>
\t\t\t<glyphOSCMode>0</glyphOSCMode>
\t\t\t<animateFlag>0</animateFlag>
\t\t\t<parameterColorSpaceID>3</parameterColorSpaceID>
\t\t\t<savePreviewMovie>0</savePreviewMovie>
\t\t\t<Object3DEnvironments>100</Object3DEnvironments>
\t\t\t<DRTSupport>1</DRTSupport>
\t\t\t<onHDRDisplay>0</onHDRDisplay>
\t\t</sceneSettings>
\t\t<publishSettings>
\t\t\t<version>2</version>
\t\t\t<target object="710000005" channel="./100/101" name="磨皮" />
\t\t\t<target object="710000005" channel="./100/102" name="祛黑眼圈" />
\t\t\t<target object="710000005" channel="./100/103" name="美白" />
\t\t\t<target object="710000005" channel="./100/104" name="白牙" />
\t\t\t<target object="710000005" channel="./200/201" name="流畅脸" />
\t\t\t<target object="710000005" channel="./200/207" name="小脸" />
\t\t\t<target object="710000005" channel="./200/202" name="瘦脸" />
\t\t\t<target object="710000005" channel="./200/208" name="窄脸" />
\t\t\t<target object="710000005" channel="./200/209" name="下颌线" />
\t\t\t<target object="710000005" channel="./200/210" name="下颌骨" />
\t\t\t<target object="710000005" channel="./200/211" name="颧骨" />
\t\t\t<target object="710000005" channel="./200/212" name="短脸" />
\t\t\t<target object="710000005" channel="./200/203" name="V脸" />
\t\t\t<target object="710000005" channel="./200/213" name="下巴长短" />
\t\t\t<target object="710000005" channel="./200/214" name="下庭" />
\t\t\t<target object="710000005" channel="./200/215" name="中庭" />
\t\t\t<target object="710000005" channel="./200/216" name="上庭" />
\t\t\t<target object="710000005" channel="./200/217" name="发际线" />
\t\t\t<target object="710000005" channel="./200/204" name="大眼" />
\t\t\t<target object="710000005" channel="./200/205" name="遮罩扩展" />
\t\t\t<target object="710000005" channel="./200/206" name="遮罩羽化" />
\t\t\t<target object="710000005" channel="./300/301" name="时域防抖平滑" />
\t\t\t<target object="710000005" channel="./300/302" name="调试视图" />
\t\t\t<target object="710000005" channel="./300/303" name="插件版本" />
\t\t\t<target object="710000005" channel="./300/304" name="检查 / 一键更新" />
\t\t</publishSettings>
\t\t<currentFrame>0 1 1 0</currentFrame>
\t\t<currentObject>710000001</currentObject>
\t\t<activeLayer>710000003</activeLayer>
\t\t<timeRange offset="0 1 1 0" duration="10 1 1 0" />
\t\t<playRange offset="0 1 1 0" duration="10 1 1 0" />
\t\t<flags>1</flags>
\t\t<audioTracks>0</audioTracks>
\t\t<timemarkerset />
\t\t<guideset />
\t\t<curvesets selected="1" />
\t\t<scenenode name="Project" id="710000001" factoryID="4" version="5">
\t\t\t<scenenode name="Widget" id="710000002" factoryID="2" version="5">
\t\t\t\t<flags>0</flags>
\t\t\t\t<timing in="0 1 1 0" out="-4004 120000 1 0" offset="0 1 1 0" />
\t\t\t\t<foldFlags>0</foldFlags>
\t\t\t\t<baseFlags>16</baseFlags>
\t\t\t\t<parameter name="Properties" id="1" flags="8589938704" />
\t\t\t\t<parameter name="Object" id="2" flags="8589938704">
\t\t\t\t\t<parameter name="Options" id="103" flags="8589938688" />
\t\t\t\t\t<parameter name="Hidden" id="102" flags="8589934608" default="0" value="1" />
\t\t\t\t\t<parameter name="Snapshots" id="101" flags="8589938706" />
\t\t\t\t\t<parameter name="Widget" id="100" flags="8589934608" default="1.7777777777777777" value="1.7777777777777777" />
\t\t\t\t</parameter>
\t\t\t</scenenode>
\t\t\t<flags>0</flags>
\t\t\t<timing in="0 1 1 0" out="-4004 120000 1 0" offset="0 1 1 0" />
\t\t\t<foldFlags>0</foldFlags>
\t\t\t<baseFlags>268435473</baseFlags>
\t\t\t<parameter name="Properties" id="1" flags="8589938704">
\t\t\t\t<parameter name="HDR White Level" id="103" default="0.95" value="0.95" />
\t\t\t</parameter>
\t\t\t<parameter name="Object" id="2" flags="8589938705" />
\t\t</scenenode>
\t\t<layer name="{EFFECT_NAME}" id="710000003">
\t\t\t<scenenode name="Effect Source" id="710000004" factoryID="3" version="5">
\t\t\t\t<validTracks>1</validTracks>
\t\t\t\t<aspectRatio>1</aspectRatio>
\t\t\t\t<flags>0</flags>
\t\t\t\t<timing in="0 1 1 0" out="299 30 1 0" offset="0 1 1 0" />
\t\t\t\t<foldFlags>16385</foldFlags>
\t\t\t\t<baseFlags>524304</baseFlags>
\t\t\t\t<parameter name="Properties" id="1" flags="8589938704">
\t\t\t\t\t<parameter name="Cinematic" id="344" flags="8589938706">
\t\t\t\t\t\t<foldFlags>131076</foldFlags>
\t\t\t\t\t\t<parameter name="Depth of Field" id="346" flags="8589934608" default="1.3999999999999999" value="2" />
\t\t\t\t\t\t<parameter name="Focus Point" id="348" flags="8589938706">
\t\t\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t\t\t</parameter>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Lighting" id="230" flags="8589938706">
\t\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Shadows" id="234" flags="8589938706">
\t\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Reflection" id="223" flags="8589971474">
\t\t\t\t\t\t<foldFlags>131087</foldFlags>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Color" id="243" flags="8589938688">
\t\t\t\t\t\t<parameter name="Conversion Version" id="245" flags="8589934610" default="1" value="2" />
\t\t\t\t\t\t<parameter name="Conversion Type" id="247" flags="8590032912" default="2" value="2" />
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Media" id="324" flags="8589938704">
\t\t\t\t\t\t<foldFlags>4</foldFlags>
\t\t\t\t\t\t<parameter name="Source Media" id="300" flags="12901744656" default="710000006" value="710000006" />
\t\t\t\t\t\t<parameter name="Source Media" id="325" flags="8590000146" />
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Page Number" id="301" flags="8589934610" default="1" value="1" />
\t\t\t\t\t<parameter name="Retime Value" id="304" flags="8590066066">
\t\t\t\t\t\t<curve type="1" default="1" value="1" round="0" retimingExtrapolation="1">
\t\t\t\t\t\t\t<numberOfKeypoints>2</numberOfKeypoints>
\t\t\t\t\t\t\t<keypoint interpolation="1" flags="0">
\t\t\t\t\t\t\t\t<time>0 1 1 0</time>
\t\t\t\t\t\t\t\t<value>1</value>
\t\t\t\t\t\t\t</keypoint>
\t\t\t\t\t\t\t<keypoint interpolation="1" flags="0">
\t\t\t\t\t\t\t\t<time>10 1 1 0</time>
\t\t\t\t\t\t\t\t<value>301</value>
\t\t\t\t\t\t\t</keypoint>
\t\t\t\t\t\t</curve>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Retime Value Cache" id="319" flags="8590065810">
\t\t\t\t\t\t<curve type="1" default="1" value="1">
\t\t\t\t\t\t\t<numberOfKeypoints>2</numberOfKeypoints>
\t\t\t\t\t\t\t<keypoint interpolation="1" flags="128">
\t\t\t\t\t\t\t\t<time>0 1 1 0</time>
\t\t\t\t\t\t\t\t<value>1</value>
\t\t\t\t\t\t\t</keypoint>
\t\t\t\t\t\t\t<keypoint interpolation="1" flags="128">
\t\t\t\t\t\t\t\t<time>10 1 1 0</time>
\t\t\t\t\t\t\t\t<value>301</value>
\t\t\t\t\t\t\t</keypoint>
\t\t\t\t\t\t</curve>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Duration Cache" id="320" flags="8589934610" default="0" value="300" />
\t\t\t\t</parameter>
\t\t\t\t<parameter name="Object" id="2" flags="8589938704">
\t\t\t\t\t<parameter name="Drop Zone" id="311" flags="8589934738" default="0" value="1" />
\t\t\t\t\t<parameter name="Type" id="321" flags="8590000146" default="0" value="3" />
\t\t\t\t\t<parameter name="Pan" id="326" flags="77309415442">
\t\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Scale" id="327" flags="77309415442">
\t\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Fill Opaque" id="328" flags="8589934608" default="0" value="0" />
\t\t\t\t\t<parameter name="Fill Color" id="329" flags="8589938704">
\t\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Clear" id="315" flags="8606777360" default="0" value="0" />
\t\t\t\t\t<parameter name="Width" id="313" flags="8589934610" default="1" value="1920" />
\t\t\t\t\t<parameter name="Height" id="314" flags="8589934610" default="1" value="1080" />
\t\t\t\t</parameter>
\t\t\t\t<filter name="{EFFECT_NAME}" id="710000005" factoryID="6" pluginUUID="{PLUGIN_UUID}" pluginVersion="{PLUGIN_VERSION}" pluginName="{EFFECT_NAME}" pluginDynamicParams="0">
\t\t\t\t\t<timing in="0 1 1 0" out="299 30 1 0" offset="0 1 1 0" />
\t\t\t\t\t<baseFlags>8589934608</baseFlags>
\t\t\t\t\t<parameter name="皮肤与气色" id="100" flags="8589938704">
\t\t\t\t\t\t<parameter name="磨皮" id="101" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="祛黑眼圈" id="102" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="美白" id="103" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="白牙" id="104" flags="12901679120" default="0" value="0" />
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="脸型与五官" id="200" flags="8589938704">
\t\t\t\t\t\t<parameter name="流畅脸" id="201" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="小脸" id="207" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="瘦脸" id="202" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="窄脸" id="208" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="下颌线" id="209" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="下颌骨" id="210" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="颧骨" id="211" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="短脸" id="212" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="V脸" id="203" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="下巴长短" id="213" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="下庭" id="214" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="中庭" id="215" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="上庭" id="216" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="发际线" id="217" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="大眼" id="204" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="遮罩扩展" id="205" flags="12901679120" default="0" value="0" />
\t\t\t\t\t\t<parameter name="遮罩羽化" id="206" flags="12901679120" default="55" value="55" />
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="稳定与调试" id="300" flags="8589938704">
\t\t\t\t\t\t<parameter name="时域防抖平滑" id="301" flags="12901679120" default="1" value="1" />
\t\t\t\t\t\t<parameter name="调试视图" id="302" flags="12901744656" default="0" value="0" />
\t\t\t\t\t\t<parameter name="插件版本" id="303" flags="12901744656">
\t\t\t\t\t\t\t<text>v1.0.1（点击下方检查更新）</text>
\t\t\t\t\t\t</parameter>
\t\t\t\t\t\t<parameter name="检查 / 一键更新" id="304" />
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Mix" id="10001" flags="12884901888" default="1" value="1" />
\t\t\t\t\t<parameter name="Flip" id="10002" flags="12889161760" default="0" value="0" />
\t\t\t\t\t<parameter name="Input Points" id="10003" flags="12889161760" default="1" value="1" />
\t\t\t\t\t<parameter name="Publish OSC" id="10005" flags="12901679104" default="0" value="0" />
\t\t\t\t</filter>
\t\t\t</scenenode>
\t\t\t<aspectRatio>1</aspectRatio>
\t\t\t<flags>0</flags>
\t\t\t<timing in="0 1 1 0" out="299 30 1 0" offset="0 1 1 0" />
\t\t\t<foldFlags>0</foldFlags>
\t\t\t<baseFlags>524304</baseFlags>
\t\t\t<parameter name="Properties" id="1" flags="8589938704">
\t\t\t\t<parameter name="Lighting" id="230" flags="8589938706">
\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t</parameter>
\t\t\t\t<parameter name="Shadows" id="234" flags="8589938706">
\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t</parameter>
\t\t\t\t<parameter name="Reflection" id="223" flags="8589971474">
\t\t\t\t\t<foldFlags>131087</foldFlags>
\t\t\t\t</parameter>
\t\t\t</parameter>
\t\t\t<parameter name="Object" id="2" flags="8589938704">
\t\t\t\t<parameter name="Type" id="307" flags="12901679120" default="0" value="0" />
\t\t\t\t<parameter name="Fixed Width" id="302" flags="12901679124" default="1920" value="1920" />
\t\t\t\t<parameter name="Fixed Height" id="303" flags="12901679124" default="1080" value="1080" />
\t\t\t\t<parameter name="Flatten" id="311" flags="8589934610" default="0" value="0" />
\t\t\t\t<parameter name="Layer Order" id="305" flags="8589934610" default="0" value="0" />
\t\t\t\t<parameter name="Aperture Width" id="312" flags="12884901906" default="1920" value="1920" />
\t\t\t\t<parameter name="Aperture Height" id="313" flags="12884901906" default="1080" value="1080" />
\t\t\t\t<parameter name="New Fixed Res Behavior" id="315" flags="8594194480" default="1" value="0" />
\t\t\t</parameter>
\t\t</layer>
\t\t<footage name="Effect Source Media" id="710000007">
\t\t\t<clip name="Effect Source" id="710000006">
\t\t\t\t<pathURL>Drop Zone.tiff</pathURL>
\t\t\t\t<missingWidth>1200</missingWidth>
\t\t\t\t<missingHeight>1200</missingHeight>
\t\t\t\t<missingDuration>0.033333333333333333</missingDuration>
\t\t\t\t<creationDuration>1</creationDuration>
\t\t\t\t<mediaID />
\t\t\t\t<flags>0</flags>
\t\t\t\t<timing in="0 1 1 0" out="0 120000 1 0" offset="0 1 1 0" />
\t\t\t\t<foldFlags>0</foldFlags>
\t\t\t\t<baseFlags>524304</baseFlags>
\t\t\t\t<parameter name="Properties" id="1" flags="8589938704" />
\t\t\t\t<parameter name="Object" id="2" flags="8589938704">
\t\t\t\t\t<parameter name="Pixel Aspect Ratio" id="104" flags="12884901888" default="1" value="1" />
\t\t\t\t\t<parameter name="Frame Rate" id="107" flags="8589934592" default="0" value="30" />
\t\t\t\t\t<parameter name="Fixed Width" id="114" flags="12884901888" default="600" value="600" />
\t\t\t\t\t<parameter name="Fixed Height" id="115" flags="12884901888" default="600" value="600" />
\t\t\t\t\t<parameter name="Use Background Color" id="116" flags="8589934594" default="0" value="0" />
\t\t\t\t\t<parameter name="Background Color" id="117" flags="8589971458">
\t\t\t\t\t\t<foldFlags>15</foldFlags>
\t\t\t\t\t\t<parameter name="Red" id="1" flags="8589967376" default="1" value="1" />
\t\t\t\t\t\t<parameter name="Green" id="2" flags="8589967376" default="1" value="1" />
\t\t\t\t\t\t<parameter name="Blue" id="3" flags="8589967376" default="1" value="1" />
\t\t\t\t\t</parameter>
\t\t\t\t\t<parameter name="Missing Is Still" id="128" flags="8589934610" default="0" value="1" />
\t\t\t\t</parameter>
\t\t\t</clip>
\t\t\t<flags>0</flags>
\t\t\t<timing in="0 1 1 0" out="0 120000 1 0" offset="0 1 1 0" />
\t\t\t<foldFlags>0</foldFlags>
\t\t\t<baseFlags>524304</baseFlags>
\t\t\t<parameter name="Properties" id="1" flags="8589938704" />
\t\t\t<parameter name="Object" id="2" flags="8589938704" />
\t\t</footage>
\t</scene>
</ozml>
"""


def generate_thumbnails(out_dir: Path) -> None:
    """Render sleek 虚空光脸 · PaoBeauty thumbnails (large.png 640x360, small.png 192x108)."""
    swift_code = r'''
import AppKit
import Foundation

let args = CommandLine.arguments
let outDir = args[1]

func renderThumbnail(width: Int, height: Int, path: String) {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { fatalError("Cannot allocate bitmap") }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let w = CGFloat(width)
    let h = CGFloat(height)
    let rect = NSRect(x: 0, y: 0, width: w, height: h)

    // Deep obsidian cosmos background
    let bg = NSGradient(colors: [
        NSColor(calibratedRed: 0.035, green: 0.042, blue: 0.075, alpha: 1.0),
        NSColor(calibratedRed: 0.065, green: 0.078, blue: 0.135, alpha: 1.0),
        NSColor(calibratedRed: 0.040, green: 0.048, blue: 0.090, alpha: 1.0)
    ])!
    bg.draw(in: rect, angle: -32)

    // Diffused cosmos violet & cyan light orbs
    let cs = CGColorSpaceCreateDeviceRGB()
    if let violetGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.42, green: 0.24, blue: 0.95, alpha: 0.34).cgColor,
            NSColor(calibratedRed: 0.42, green: 0.24, blue: 0.95, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawRadialGradient(
            violetGrad,
            startCenter: CGPoint(x: w * 0.26, y: h * 0.68), startRadius: 0,
            endCenter: CGPoint(x: w * 0.26, y: h * 0.68), endRadius: h * 0.72,
            options: []
        )
    }
    if let cyanGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.08, green: 0.78, blue: 0.92, alpha: 0.26).cgColor,
            NSColor(calibratedRed: 0.08, green: 0.78, blue: 0.92, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawRadialGradient(
            cyanGrad,
            startCenter: CGPoint(x: w * 0.76, y: h * 0.34), startRadius: 0,
            endCenter: CGPoint(x: w * 0.76, y: h * 0.34), endRadius: h * 0.68,
            options: []
        )
    }

    // Subtle geometric halo frame (cosmos lens motif)
    let cx = w * 0.5
    let cy = h * 0.54
    let r = h * 0.28
    let halo = NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r * 1.08, width: r * 2.0, height: r * 2.16))
    halo.lineWidth = max(1.0, h / 170.0)
    NSColor(calibratedRed: 0.72, green: 0.88, blue: 1.0, alpha: 0.32).setStroke()
    halo.stroke()

    let innerR = r * 0.72
    let innerHalo = NSBezierPath(ovalIn: NSRect(x: cx - innerR, y: cy - innerR * 1.08, width: innerR * 2.0, height: innerR * 2.16))
    innerHalo.lineWidth = max(0.8, h / 240.0)
    NSColor(calibratedRed: 0.60, green: 0.45, blue: 0.98, alpha: 0.30).setStroke()
    innerHalo.stroke()

    // Subtle brand label: 虚空光脸
    let brandFont = NSFont.systemFont(ofSize: h * 0.068, weight: .medium)
    let brandAttrs: [NSAttributedString.Key: Any] = [
        .font: brandFont,
        .kern: h * 0.018,
        .foregroundColor: NSColor(calibratedRed: 0.78, green: 0.84, blue: 0.96, alpha: 0.82)
    ]
    let brand = "虚空光脸" as NSString
    let brandSize = brand.size(withAttributes: brandAttrs)
    brand.draw(at: NSPoint(x: (w - brandSize.width) * 0.5, y: h * 0.57), withAttributes: brandAttrs)

    // Bold clean main title: PaoBeauty
    let titleFont = NSFont.systemFont(ofSize: h * 0.165, weight: .semibold)
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .kern: h * 0.008,
        .foregroundColor: NSColor.white
    ]
    let title = "PaoBeauty" as NSString
    let titleSize = title.size(withAttributes: titleAttrs)
    title.draw(at: NSPoint(x: (w - titleSize.width) * 0.5, y: h * 0.35), withAttributes: titleAttrs)

    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("PNG encoding failed")
    }
    try! png.write(to: URL(fileURLWithPath: path))
}

renderThumbnail(width: 640, height: 360, path: outDir + "/large.png")
renderThumbnail(width: 192, height: 108, path: outDir + "/small.png")
'''
    for name in ("large.png", "small.png"):
        target = out_dir / name
        if target.exists():
            subprocess.run(["chflags", "nouchg", str(target)], check=False)
    subprocess.run(["swift", "-", str(out_dir)], input=swift_code, text=True, check=True)


def resolve_channel(node: ET.Element, channel: str) -> ET.Element:
    if not channel.startswith("./"):
        raise ValueError(f"Channel must start with './': {channel}")
    cur = node
    for part in channel[2:].split("/"):
        found = cur.find(f"parameter[@id='{part}']")
        if found is None:
            raise ValueError(f"Unresolved channel '{channel}' on object id='{node.get('id')}'")
        cur = found
    return cur


def validate() -> None:
    if not MOEF_PATH.is_file():
        raise FileNotFoundError(f"Missing template file: {MOEF_PATH}")
    if not (TEMPLATE_DIR / "Drop Zone.tiff").is_file():
        raise FileNotFoundError("Missing Drop Zone.tiff beside .moef template")
    if not (TEMPLATE_DIR / "large.png").is_file() or not (TEMPLATE_DIR / "small.png").is_file():
        raise FileNotFoundError("Missing large.png or small.png preview thumbnail")

    info = plistlib.loads(PLUGIN_PLIST.read_bytes())
    plugin_entries = info.get("ProPlugPlugInList", [])
    if len(plugin_entries) != 1:
        raise ValueError("Expected exactly 1 entry in ProPlugPlugInList")
    expected_uuid = plugin_entries[0]["uuid"]

    root = ET.parse(MOEF_PATH).getroot()
    filters = [el for el in root.iter("filter") if el.get("pluginUUID") == expected_uuid]
    if len(filters) != 1:
        raise ValueError(f"Expected 1 filter matching UUID {expected_uuid}, found {len(filters)}")
    flt = filters[0]

    entities = [
        el for el in root.iter()
        if el.tag in {"scenenode", "layer", "group", "filter", "clip", "footage"}
    ]
    ids = [el.get("id") for el in entities]
    if None in ids or len(ids) != len(set(ids)):
        raise ValueError("Duplicate or missing entity ID in .moef XML")
    by_id = dict(zip(ids, entities))

    targets = root.findall("./scene/publishSettings/target")
    if len(targets) != 25:
        raise ValueError(f"Expected exactly 25 clean publishSettings targets (zero headers), got {len(targets)}")

    for t in targets:
        obj_id = t.get("object")
        ch = t.get("channel")
        if obj_id not in by_id:
            raise ValueError(f"publishSettings references unknown object id={obj_id}")
        resolve_channel(by_id[obj_id], ch)

    source = by_id.get("710000004")
    if source is None:
        raise ValueError("Missing Effect Source scenenode 710000004")
    if resolve_channel(source, "./1/324/300").get("value") != "710000006":
        raise ValueError("Broken Source Media reference")
    if resolve_channel(source, "./2/311").get("value") != "1":
        raise ValueError("Drop Zone flag must be 1")
    if resolve_channel(source, "./2/321").get("value") != "3":
        raise ValueError("Effect Source Type must be 3")

    expected_channels = [
        "./100/101", "./100/102", "./100/103", "./100/104",
        "./200/201", "./200/207", "./200/202", "./200/208",
        "./200/209", "./200/210", "./200/211", "./200/212",
        "./200/203", "./200/213", "./200/214", "./200/215",
        "./200/216", "./200/217", "./200/204", "./200/205",
        "./200/206",
        "./300/301", "./300/302", "./300/303", "./300/304",
    ]
    for ch in expected_channels:
        resolve_channel(flt, ch)

    print(f"OK: validated {MOEF_PATH.name} (UUID={expected_uuid}, targets={len(targets)}, entities={len(entities)})")


def generate() -> None:
    TEMPLATE_DIR.mkdir(parents=True, exist_ok=True)
    MOEF_PATH.write_text(MOEF_XML, encoding="utf-8")

    dz_dst = TEMPLATE_DIR / "Drop Zone.tiff"
    if not DROP_ZONE_SRC.is_file():
        raise FileNotFoundError(f"FCP built-in Drop Zone.tiff not found at: {DROP_ZONE_SRC}")
    shutil.copy2(DROP_ZONE_SRC, dz_dst)

    generate_thumbnails(TEMPLATE_DIR)
    print(f"OK: generated template bundle at {TEMPLATE_DIR}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--validate", action="store_true", help="Validate generated .moef XML and resources")
    parser.add_argument("--validate-only", action="store_true", help="Skip generation, validate existing files only")
    args = parser.parse_args()

    if not args.validate_only:
        generate()
    if args.validate or args.validate_only:
        validate()
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
