from pathlib import Path
import ctypes as C,re,ast,json,os,sys


import ctypes.util
cpp_path=Path(sys.argv[1])
report_path=Path(sys.argv[2])
vtf='--vtf' in sys.argv
no_fragment_highp='--no-fragment-highp' in sys.argv
os.environ.setdefault('EGL_PLATFORM','surfaceless')
os.environ.setdefault('MESA_GLES_VERSION_OVERRIDE','2.0')
e=C.CDLL(ctypes.util.find_library('EGL'),mode=C.RTLD_GLOBAL)
g=C.CDLL(ctypes.util.find_library('GLESv2'),mode=C.RTLD_GLOBAL)
def fn(lib,name,result,args):
 f=getattr(lib,name);f.restype=result;f.argtypes=args;return f
P=C.c_void_p;I=C.c_int;U=C.c_uint
getdisplay=fn(e,'eglGetDisplay',P,[P]);initialize=fn(e,'eglInitialize',U,[P,C.POINTER(I),C.POINTER(I)]);choose=fn(e,'eglChooseConfig',U,[P,C.POINTER(I),C.POINTER(P),I,C.POINTER(I)]);context=fn(e,'eglCreateContext',P,[P,P,P,C.POINTER(I)]);surface=fn(e,'eglCreatePbufferSurface',P,[P,P,C.POINTER(I)]);current=fn(e,'eglMakeCurrent',U,[P,P,P,P]);geterr=fn(e,'eglGetError',I,[])
d=getdisplay(None);major=I();minor=I();assert initialize(d,C.byref(major),C.byref(minor)),hex(geterr())
attrs=(I*13)(0x3033,1,0x3040,4,0x3024,8,0x3023,8,0x3022,8,0x3021,8,0x3038);cfg=P();num=I();assert choose(d,attrs,C.byref(cfg),1,C.byref(num)) and num.value>0
ctx=context(d,cfg,None,(I*3)(0x3098,2,0x3038));assert ctx,hex(geterr());s=surface(d,cfg,(I*5)(0x3057,16,0x3056,16,0x3038));assert s and current(d,s,s,ctx),hex(geterr())
getstr=fn(g,'glGetString',C.c_char_p,[U]);create=fn(g,'glCreateShader',U,[U]);source=fn(g,'glShaderSource',None,[U,I,C.POINTER(C.c_char_p),C.POINTER(I)]);compile_=fn(g,'glCompileShader',None,[U]);getiv=fn(g,'glGetShaderiv',None,[U,U,C.POINTER(I)]);info=fn(g,'glGetShaderInfoLog',None,[U,I,C.POINTER(I),C.c_char_p]);delete=fn(g,'glDeleteShader',None,[U]);
def convert(text,vertex):
 text=re.sub(r'\bin\b','attribute' if vertex else 'varying',text)
 if vertex:text=re.sub(r'\bout\b','varying',text)
 else:
  text=re.sub(r'\bout\s+(?:(?:LOW_P|MEDIUM_P|HIGH_P)\s+)?vec4\s+v_FragColor\s*;','',text)
  text=re.sub(r'\bv_FragColor\b','gl_FragColor',text)
 text=re.sub(r'\btexture\s*\(','texture2D(',text)
 return '#version 100\n'+text
cpp=cpp_path.read_text();results=[]; compiled={}
for name,raw in re.findall(r'char const (\w+)\[\] = "(.*?)";',cpp,re.S):
 text=ast.literal_eval('"'+raw.replace('\\\n','')+'"');vertex=name.endswith('VSH');text=text.replace('#ifdef GL_FRAGMENT_PRECISION_HIGH','#if 0') if no_fragment_highp else text;converted='#version 100\n'+('#define ENABLE_VTF\n' if vtf else '')+text
 shader=create(0x8b31 if vertex else 0x8b30);data=converted.encode();ptr=C.c_char_p(data);length=I(len(data));source(shader,1,C.byref(ptr),C.byref(length));compile_(shader);ok=I();getiv(shader,0x8b81,C.byref(ok));buf=C.create_string_buffer(8192);info(shader,len(buf),None,buf)
 results.append({'shader':name,'ok':bool(ok.value),'log':buf.value.decode(errors='replace')});compiled[name]=shader

print('GL:',getstr(0x1f02).decode(),'renderer:',getstr(0x1f01).decode());print('Shaders:',len(results),'passed:',sum(x['ok'] for x in results))
for x in results:
 if not x['ok']:print(x['shader'],x['log'][:500])

newprogram=fn(g,'glCreateProgram',U,[]);attach=fn(g,'glAttachShader',None,[U,U]);link=fn(g,'glLinkProgram',None,[U]);programiv=fn(g,'glGetProgramiv',None,[U,U,C.POINTER(I)]);programlog=fn(g,'glGetProgramInfoLog',None,[U,I,C.POINTER(I),C.c_char_p]);delprogram=fn(g,'glDeleteProgram',None,[U])
links=[]
for vs,fs in re.findall(r'GLProgramInfo\("(\w+)", "(\w+)"',cpp):
 p=newprogram();attach(p,compiled[vs]);attach(p,compiled[fs]);link(p);ok=I();programiv(p,0x8b82,C.byref(ok));buf=C.create_string_buffer(8192);programlog(p,len(buf),None,buf);links.append({'vertex':vs,'fragment':fs,'ok':bool(ok.value),'log':buf.value.decode(errors='replace')});delprogram(p)
print('Programs:',len(links),'linked:',sum(x['ok'] for x in links))
for x in links:
 if not x['ok']:print(x['vertex'],x['fragment'],x['log'][:500])
version=getstr(0x1f02).decode()
report_path.write_text(json.dumps({'version':version,'renderer':getstr(0x1f01).decode(),'vtf':vtf,'forced_no_fragment_highp':no_fragment_highp,'shaders':results,'programs':links},indent=2))
assert version.startswith('OpenGL ES 2.0'),version
assert len(results)>80 and len(links)>50
assert all(x['ok'] for x in results+links),'ES2 shader compilation or linking failed'

