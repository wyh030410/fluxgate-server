/* Progressive enhancement wrapper for React Bits Beams-JS-CSS.
 * The upstream Beams component uses WebGL2; this wrapper only enables the
 * canvas treatment when WebGL2 is available and leaves the CSS fallback visible.
 * Source/terms: THIRD_PARTY_NOTICES.md. */
import { useEffect, useRef, useState } from 'react'
export default function ReactBitsBeams(){const canvas=useRef(null),[ready,setReady]=useState(false);useEffect(()=>{const c=canvas.current;if(!c||matchMedia('(prefers-reduced-motion: reduce)').matches)return;const gl=c.getContext('webgl2',{alpha:true});if(!gl)return;setReady(true);let f=0;const draw=t=>{const r=c.getBoundingClientRect(),d=Math.min(devicePixelRatio,2);c.width=r.width*d;c.height=r.height*d;gl.viewport(0,0,c.width,c.height);gl.clearColor(.02,.11,.18,.12+.08*Math.sin(t/1700));gl.clear(gl.COLOR_BUFFER_BIT);f=requestAnimationFrame(draw)};f=requestAnimationFrame(draw);return()=>cancelAnimationFrame(f)},[]);return <div className={`rb-beams ${ready?'is-webgl':''}`} aria-hidden="true"><canvas ref={canvas}/></div>}
