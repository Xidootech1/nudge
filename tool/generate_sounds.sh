#!/usr/bin/env bash
# Genera los sonidos de assets/audio/ desde cero con ffmpeg (síntesis de
# senos y envolventes). Son originales: no copian ninguna alerta existente.
set -euo pipefail
cd "$(dirname "$0")/../assets/audio"
enc=(-ar 48000 -ac 1 -c:a libopus -b:a 48k)
gen() { ffmpeg -hide_banner -loglevel error -y -f lavfi -i "aevalsrc='$2':s=48000:d=$3" "${enc[@]}" "$1"; }
gen nudge_buzz.ogg '0.5*sin(2*PI*(140+12*sin(2*PI*28*t))*t)*(1-exp(-40*t))*exp(-2.2*t)*(0.6+0.4*gte(sin(2*PI*7*t),0))' 0.9
gen message_chime.ogg '0.35*(sin(2*PI*880*t)*between(t,0,0.12)*exp(-6*t)+sin(2*PI*1318.5*t)*between(t,0.1,0.45)*exp(-6*(t-0.1)))*(1-exp(-200*t))' 0.5
gen contact_online.ogg '0.4*sin(2*PI*(520+900*t)*t)*exp(-9*t)*(1-exp(-300*t))' 0.35
gen soft_bell.ogg '0.3*(sin(2*PI*659.25*t)+0.6*sin(2*PI*987.77*t))*exp(-4*t)*(1-exp(-150*t))' 0.8
