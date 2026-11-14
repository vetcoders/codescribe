#!/usr/bin/env python3
"""Analyze 8 accent × 4 appearance AppKit probe readings; no macOS settings writes."""
import json, math
from pathlib import Path

HERE=Path(__file__).resolve().parent
MEASURE=json.loads((HERE/'accent-measurements.json').read_text())
SHEETS=HERE/'custom-samples.json'
ACCENTS=('blue','purple','pink','red','orange','yellow','green','graphite')
VARIANTS=(('L','off','aqua','jasny'),('D','off','darkAqua','ciemny'),('HC L','on','accessibilityHighContrastAqua','jasny'),('HC D','on','accessibilityHighContrastDarkAqua','ciemny'))
STATES=('systemOrange','systemIndigo','systemGreen','systemRed','systemYellow')
def lin(v): return v/12.92 if v<=.04045 else ((v+.055)/1.055)**2.4
def luminance(c):
    r,g,b=map(lin,c); return .2126*r+.7152*g+.0722*b
def ratio(c,bg):
    a,b=sorted((luminance(c),luminance(bg))); return (b+.05)/(a+.05)
def oklch(c):
    r,g,b=map(lin,c)
    l=(.4122214708*r+.5363325363*g+.0514459929*b)**(1/3)
    m=(.2119034982*r+.6806995451*g+.1073969566*b)**(1/3)
    s=(.0883024619*r+.2817188376*g+.6299787005*b)**(1/3)
    L=.2104542553*l+.7936177850*m-.0040720468*s
    a=1.9779984951*l-2.4285922050*m+.4505937099*s
    b=.0259040371*l+.7827717662*m-.8086757660*s
    return (L,math.hypot(a,b),math.atan2(b,a))
def distance(x,y):
    L,C,h=x; l,c,k=y
    return math.sqrt(max(0,(L-l)**2+(C-c)**2+2*C*c*(1-math.cos(h-k))))
def color(x):
    vals=[x[k] for k in ('red','green','blue','alpha')]
    if any(not isinstance(v,(int,float)) or not math.isfinite(v) or not 0<=v<=1 for v in vals): raise ValueError(f'invalid color {x}')
    return vals
def polar(c):
    l,ch,h=oklch(c); return {'L':l,'C':ch,'H_degrees':math.degrees(h)%360 if ch>1e-7 else None}
def composite(c,bg): return [c[3]*c[i]+(1-c[3])*bg[i] for i in range(3)]
def fmt(x): return f'{x:.4f}'
assert abs(ratio((0,0,0),(1,1,1))-21)<1e-12
assert abs(oklch((1,1,1))[0]-1)<1e-7 and oklch((0,0,0))[0]==0
assert abs(distance((.5,.2,0),(.5,.2,math.pi))-.4)<1e-12
assert abs(distance((.5,0,0),(.5,.2,1.3))-.2)<1e-12
surfaces=json.loads(SHEETS.read_text())['surfaces']
assert all(sum(t in s['themes'] for s in surfaces)==4 for t in ('jasny','ciemny'))
rows=[]
for accent in ACCENTS:
    for variant,setting,appearance,theme in VARIANTS:
        path=f'accent-measurements.json#/{accent}-{setting}'
        data=MEASURE[f'{accent}-{setting}']
        expected=setting=='on'
        if data['accessibility_increase_contrast'] is not expected: raise ValueError(f'{path}: HC flag mismatch')
        colors=data['appkit'][appearance]
        a=color(colors['controlAccentColor'])
        states={name:color(colors[name]) for name in STATES}
        ratios={s['symbol']:ratio(composite(a,s['rgb_srgb']),s['rgb_srgb']) for s in surfaces if theme in s['themes']}
        distances={name:distance(oklch(a[:3]),oklch(state[:3])) for name,state in states.items()}
        rows.append({'accent':accent,'variant':variant,'source':str(path),'appearance':appearance,'rgba':a,'approx_hex':colors['controlAccentColor']['approx_hex'],'oklch':polar(a[:3]),'sheet_contrast':{'min':min(ratios.values()),'max':max(ratios.values()),'individual':ratios},'state_rgba':states,'delta_e_ok':distances,'nearest':min(distances,key=distances.get)})
assert len(rows)==32
(HERE/'accent-analysis.json').write_text(json.dumps({'rows':rows,'sheet_source':SHEETS.name},indent=2,ensure_ascii=False)+'\n')
print(f'Calculated {len(rows)} accent variants.')
