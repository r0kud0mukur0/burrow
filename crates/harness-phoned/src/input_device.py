"""Deliver user controls through a phone-local Linux input device.

WhatsApp's registration UI ignores Android's synthetic `input` events. Redroid
does not expose host event nodes: publish only this device in the target phone,
then remove its node before releasing the kernel device. No host /dev/input mount.
"""
import json
import re
import signal
import subprocess
import sys
import time
import uuid

LETTERS = dict(zip('qwertyuiopasdfghjklzxcvbnm',
                   [16,17,18,19,20,21,22,23,24,25,30,31,32,33,34,35,36,37,38,44,45,46,47,48,49,50]))
CHARS = {**LETTERS, **dict(zip('1234567890', range(2,12))),
         ' ':57, '-':12, '.':52, ',':51, '/':53}
SHIFTED = {'+':13, '@':3, '_':12, ':':39}
KEYS = {'back':158, 'home':172, 'enter':28, 'delete':14, 'app_switch':580}


def events_for(data, width, height):
    def point(x, y):
        if type(x) is not int or type(y) is not int or not 0 <= x < width or not 0 <= y < height:
            raise ValueError('Coordinates are off the screen')
        return [3,0,x,3,1,y]
    def key(code, shift=False):
        return ([1,42,1] if shift else []) + [1,code,1,0,0,0,1,code,0] + ([1,42,0] if shift else []) + [0,0,0]
    kind = data['kind']
    if kind == 'tap':
        return [(point(data['x'],data['y'])+[1,330,1,0,0,0], .08), ([1,330,0,0,0,0], .05)]
    if kind == 'swipe':
        start, end = point(data['x1'],data['y1']), point(data['x2'],data['y2'])
        duration = min(3000,max(50,data.get('ms') or 300))/1000
        frames = [(start+[1,330,1,0,0,0], duration/12)]
        for step in range(1,13):
            x=round(data['x1']+(data['x2']-data['x1'])*step/12)
            y=round(data['y1']+(data['y2']-data['y1'])*step/12)
            frames.append((point(x,y)+[0,0,0],duration/12))
        return frames+[([1,330,0,0,0,0],.05)]
    if kind == 'key':
        return [(key(KEYS[data['key']]),.03)]
    if kind == 'text':
        text=data['text']
        if not 1 <= len(text) <= 200: raise ValueError('Type 1 to 200 characters')
        frames=[]
        for char in text:
            if char in SHIFTED: code,shift=SHIFTED[char],True
            elif char.lower() in CHARS: code,shift=CHARS[char.lower()],char.isupper()
            else: raise ValueError('Unsupported character')
            frames.append((key(code,shift),.01))
        return frames
    raise ValueError('Unsupported control')


def registration(name, width, height):
    return {'id':1,'command':'register','name':name,'vid':4617,'pid':1,'bus':'usb',
            'configuration':[{'type':100,'data':[1,3]},
                {'type':101,'data':sorted(set(CHARS.values())|set(SHIFTED.values())|set(KEYS.values())|{42,330})},
                {'type':103,'data':[0,1]}, {'type':110,'data':[1]}],
            'abs_info':[{'code':0,'info':{'minimum':0,'maximum':width-1}},
                        {'code':1,'info':{'minimum':0,'maximum':height-1}}]}


def control(serial):
    if not re.fullmatch(r'[0-9.]+:5555',serial): raise ValueError('Invalid phone address')
    adb=['adb','-s',serial]
    def root(*args):
        return subprocess.check_output(adb+['shell','su','0']+list(args),text=True,stderr=subprocess.DEVNULL,timeout=4).strip()
    size=root('wm','size').split()[-1]
    width,height=map(int,size.split('x'))
    name='burrow-control-'+uuid.uuid4().hex
    node='/dev/input/'+name
    staging='/dev/'+name
    process=subprocess.Popen(adb+['shell','su','0','uinput','-'],stdin=subprocess.PIPE,
                             stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,text=True)
    def send(value):
        process.stdin.write(json.dumps(value)+'\n');process.stdin.flush()
    try:
        send(registration(name,width,height))
        device=None
        for _ in range(15):
            for event in root('ls','/sys/class/input').split():
                if re.fullmatch(r'event\d+',event) and root('cat',f'/sys/class/input/{event}/device/name')==name:
                    device=root('cat',f'/sys/class/input/{event}/dev');break
            if device: break
            time.sleep(.05)
        if not device or not re.fullmatch(r'13:\d+',device): raise RuntimeError('Touch device did not start')
        major,minor=device.split(':')
        root('mknod',staging,'c',major,minor)
        root('chmod','660',staging);root('chown','1000:1004',staging)
        # A hard link produces IN_CREATE after permissions are ready. EventHub
        # does not retry an initial EACCES or watch IN_MOVED_TO for a rename.
        root('ln',staging,node);root('rm',staging)
        for _ in range(20):
            if name in root('dumpsys','input'): break
            time.sleep(.05)
        else: raise RuntimeError('Android did not recognize the touch device')
        # Keep the keyboard connected across requests: plugging it in/out for
        # each keystroke recreates WhatsApp's registration activity and loses focus.
        root('settings','put','secure','show_ime_with_hard_keyboard','1')
        time.sleep(.5)
        print('ready',flush=True)
        signal.alarm(0)
        for line in sys.stdin:
            signal.alarm(25)
            data=json.loads(line)
            frames=events_for(data,width,height)
            for events,delay in frames:
                send({'id':1,'command':'inject','events':events});time.sleep(delay)
            # Let focus/navigation settle before the next control is accepted.
            if data['kind'] in ('tap','key'): time.sleep(.5)
            print('ok',flush=True)
            signal.alarm(0)
    finally:
        # Never leave a stale node that could refer to a reused kernel minor.
        for path in (node,staging):
            try: root('rm','-f',path)
            except (OSError,subprocess.SubprocessError): pass
        if process.stdin: process.stdin.close()
        try: process.wait(timeout=2)
        except subprocess.TimeoutExpired: process.kill();process.wait()


if __name__=='__main__':
    def interrupted(*_): raise TimeoutError('Phone input timed out')
    signal.signal(signal.SIGTERM,interrupted)
    signal.signal(signal.SIGALRM,interrupted)
    signal.alarm(25)
    try: control(sys.argv[1])
    except Exception:
        print('Phone input could not finish',file=sys.stderr)
        sys.exit(1)
