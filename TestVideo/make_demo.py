# Thêm tham số thứ hai bất kỳ để bỏ hình người (buổi mẫu đi kèm app).
# Video giả: sân + bóng bay đúng vật lý + tiếng đánh. Dùng để thử app trên máy ảo.
import math,random,subprocess,sys,wave,struct
from PIL import Image,ImageDraw,ImageFilter
import json
W,H,FPS,D=1920,1080,60,22
f=1450;a=math.radians(9);cam=(0.8,-6,3)
def pr(x,y,z):
    dx,dy,dz=x-cam[0],y-cam[1],z-cam[2]
    zc=dy*math.cos(a)-dz*math.sin(a); yc=-(dz*math.cos(a)+dy*math.sin(a))
    return W/2+f*dx/zc,H/2+f*yc/zc,zc
L=23.77;S=4.115
random.seed(1)
bg=Image.effect_noise((W,H),18).convert('RGB'); bg=Image.blend(bg,Image.new('RGB',(W,H),(40,90,130)),.75)
d=ImageDraw.Draw(bg)
def ln(p,q): 
    p=pr(*p);q=pr(*q); d.line((p[0],p[1],q[0],q[1]),fill='white',width=4)
for x in(-S,S): ln((x,0,0),(x,L,0))
for y in(0.001,L,L/2-6.4,L/2+6.4): ln((-S,y,0),(S,y,0))
ln((-5.5,L/2,.95),(5.5,L/2,.95))
def step(p,v,dt,spin):
    s=math.dist(v,(0,0,0)); ac=[-.0203*s*v[0],-.0203*s*v[1],-9.81+spin-.0203*s*v[2]]
    return [p[i]+v[i]*dt+.5*ac[i]*dt*dt for i in range(3)],[v[i]+ac[i]*dt for i in range(3)]
pos={};hits=[];truth=[]
def shot(t,p,v,spin,stop):
    hits.append(t); p=list(p);v=list(v);b=False;dt=1/960;land=None
    while True:
        k=round(t*FPS)
        if abs(t*FPS-k)<.032: pos[k]=tuple(p)
        p,v=step(p,v,dt,0 if b else spin); t+=dt
        if p[2]<.033 and v[2]<0:
            if b: break
            b=True;land=(round(p[0],2),round(p[1],2)); v=[v[0]*.7,v[1]*.6,-v[2]*.75]
        if b and (p[1]>stop if v[1]>0 else p[1]<stop): break
    truth.append(land); return t,p
for t0 in(3,13):
    t,p=shot(t0,(1,.5,1),(-1.5,24,5.5),-5,L+1.5)
    t,p=shot(t+.03,p,(1,-23,5.5),0,-0.5)
    t,p=shot(t+.03,p,(-1,23,6),0,L+1.5)
print('hits',[round(h,2) for h in hits],'land',truth)
out=sys.argv[1]
n=[random.uniform(-.004,.004) for _ in range(D*44100)]
for h in hits:
    for k in range(2600):
        x=k/44100; n[int(h*44100)+k]+=.4*math.exp(-x/.008)*(math.sin(2*math.pi*2300*x)+random.uniform(-.6,.6))
w=wave.open('/tmp/a.wav','wb');w.setnchannels(1);w.setsampwidth(2);w.setframerate(44100);w.writeframes(b''.join(struct.pack('<h',int(max(-1,min(1,x))*32000)) for x in n));w.close()
pp=subprocess.Popen(['ffmpeg','-v','error','-y','-f','rawvideo','-pix_fmt','rgb24','-s',f'{W}x{H}','-r',str(FPS),'-i','-','-i','/tmp/a.wav','-c:v','libx264','-crf','24','-preset','veryfast','-pix_fmt','yuv420p','-c:a','aac','-shortest',out],stdin=subprocess.PIPE)
def person(im,cx,cy,h,c,t,ph):
    # người que dày, chân tay vung liên tục để gây nhiễu cho bộ dò bóng
    q=ImageDraw.Draw(im);w=max(2,int(h*.09));s=math.sin(t*7+ph);k=math.sin(t*5+ph)
    cx+=k*h*.35
    hip=(cx,cy-h*.5);sh=(cx,cy-h*.82)
    for e in(-1,1):
        q.line((*hip,cx+e*h*.12+s*e*h*.1,cy-h*.25,cx+e*h*.15,cy),fill=(230,230,235),width=w)
        q.line((*sh,cx+e*h*.18,cy-h*(.62+.1*s*e),cx+e*h*(.25+.1*s),cy-h*(.55+.35*s*e)),fill=(210,160,130),width=w)
    q.line((*hip,*sh),fill=c,width=int(h*.22));q.ellipse((cx-h*.07,cy-h,cx+h*.07,cy-h*.86),fill=(200,150,120))
for i in range(D*FPS):
    im=bg.copy();t=i/FPS
    if len(sys.argv)<3: x,y,z=pr(-2.5,.3,0);person(im,x,y,f*1.8/z,(200,40,40),t,0)
    if len(sys.argv)<3: x,y,z=pr(1.5,L+1,0);person(im,x,y,f*1.8/z,(40,60,200),t,1.7)
    if i in pos:
        x,y,z=pr(*pos[i]);r=max(1.5,f*.0335/z);ImageDraw.Draw(im).ellipse((x-r,y-r,x+r,y+r),fill=(225,245,70))
    pp.stdin.write(im.tobytes())
pp.stdin.close();pp.wait()
print('cal',json.dumps([[round(v,1) for v in pr(x,y,0)[:2]] for x,y in((-S,0),(S,0),(S,L),(-S,L))]))
