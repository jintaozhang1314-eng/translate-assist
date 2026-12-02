"""TLS IMAP/SMTP acceptance fixture. Only binds loopback; generates synthetic mail."""
import base64
import datetime
import email.header
import json
from pathlib import Path
import re
import socketserver
import ssl
import sys
import threading
import time

root = Path(sys.argv[1])
book = Path('examples/week48-demo.xlsx').read_bytes()
payload = base64.b64encode(book)
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(root / 'fixture.crt', root / 'fixture.key')
today = datetime.datetime.now(datetime.timezone.utc)

def trace(event):
    with (root / 'commands.jsonl').open('a') as out:
        out.write(json.dumps(event) + '\n')

class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

class Imap(socketserver.StreamRequestHandler):
    def handle(self):
        send = self.wfile.write
        send(b'* OK [CAPABILITY IMAP4rev1] fixture\r\n')
        folder = 'INBOX'
        for line in self.rfile:
            tag, command = line.decode().strip().split(' ', 1)
            upper = command.upper()
            count = (100000 + (300 if (root/'next2').exists() else 150 if (root/'next').exists() else 0)) if folder=='INBOX' else 2810
            if upper.startswith('LOGIN '):
                time.sleep(.3)
            elif upper.startswith('LIST '):
                send(b'* LIST (\\Inbox) "/" "INBOX"\r\n* LIST (\\Sent) "/" "Sent"\r\n')
            elif upper.startswith('SELECT '):
                folder = 'INBOX' if 'INBOX' in upper else 'Sent'
                count = 100000 + (300 if (root/'next2').exists() else 150 if (root/'next').exists() else 0) if folder=='INBOX' else 2810
                send(f'* {count} EXISTS\r\n* FLAGS (\\Seen)\r\n* OK [UIDVALIDITY 9] ok\r\n* OK [UIDNEXT {count+1}] ok\r\n'.encode())
            elif upper.startswith('STATUS '):
                send(b'* STATUS "INBOX" (MESSAGES 100000)\r\n')
            elif upper.startswith('APPEND '):
                send(tag.encode()+b' NO no sent copy in fixture\r\n');continue
            elif upper.startswith('UID SEARCH '):
                criteria = command[len('UID SEARCH '):]
                trace(['SEARCH', folder,criteria])
                assert 'ALL' not in upper and 'CHARSET' not in upper
                if 'BEFORE' in upper:
                    ids=list(range(94801,97001)) if folder=='INBOX' else []
                    cap=re.search(r'UID 1:(\d+)', upper)
                    if cap: ids=[n for n in ids if n<=int(cap[1])]
                elif 'SINCE' in upper:
                    ids=range(97001,100001) if folder=='INBOX' else range(2631,2811)
                else:
                    start=int(re.search(r'UID (\d+):\*', upper)[1])
                    ids=range(start,count+1)
                send(('* SEARCH '+' '.join(map(str,ids))+'\r\n').encode())
            elif upper.startswith('UID FETCH '):
                _,_,sequence,fields = upper.split(' ',3)
                ids=[]
                for part in sequence.split(','):
                    a,*rest=part.split(':')
                    ids.extend(range(int(a),int(rest[0])+1) if rest else [int(a)])
                head='HEADER.FIELDS' in fields
                if head:
                    assert fields=='(UID FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[HEADER.FIELDS (DATE SUBJECT FROM TO CC MESSAGE-ID REFERENCES IN-REPLY-TO)])'
                    assert len(ids)<=100
                    if (root/'interrupt').exists() and ids[0]>=98201 and folder=='INBOX':
                        (root/'interrupt').unlink()
                        send(b'* BYE network interruption\r\n')
                        return
                    time.sleep(0.018*len(ids))
                    trace(['HEAD',folder,ids])
                lines=[]
                for uid in ids:
                    have_book=folder=='INBOX' and uid==100000
                    if head:
                        subject='表格已发' if have_book else '生产日报'
                        h=(f'Date: {today:%a, %d %b %Y %H:%M:%S +0000}\r\nFrom: owner@example.test\r\nTo: self@example.test\r\nSubject: {email.header.Header(subject,"utf-8").encode()}\r\nMessage-ID: <{folder}-{uid}@example.test>\r\n\r\n').encode()
                        lines.append(f'* 1 FETCH (UID {uid} FLAGS () INTERNALDATE "{today:%d-%b-%Y %H:%M:%S +0000}" RFC822.SIZE 500 BODY[HEADER.FIELDS (DATE SUBJECT FROM TO CC MESSAGE-ID REFERENCES IN-REPLY-TO)] {{{len(h)}}}\r\n'.encode()+h+b')\r\n')
                    elif 'BODYSTRUCTURE' in fields:
                        struct=f'(("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "7BIT" 2 1)("APPLICATION" "OCTET-STREAM" NIL NIL NIL "BASE64" {len(payload)} NIL ("ATTACHMENT" ("FILENAME" "report.xlsx")) NIL NIL) "MIXED")' if have_book else '("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "7BIT" 2 1)'
                        lines.append(f'* 1 FETCH (UID {uid} BODYSTRUCTURE {struct})\r\n'.encode())
                    else:
                        n,o,k=map(int,re.search(r'BODY.PEEK\[(\d+)\]<(\d+)\.(\d+)>',fields).groups())
                        data=(payload if n==2 else b'ok')[o:o+k]
                        lines.append(f'* 1 FETCH (UID {uid} BODY[{n}]<{o}> {{{len(data)}}}\r\n'.encode()+data+b')\r\n')
                # IMAP responses include sequence positions; all client commands must use UID.
                send(b''.join(row.replace(b'* 1 FETCH',f'* {i} FETCH'.encode(),1) for i,row in enumerate(lines,1)))
            else:
                raise ValueError('Unexpected IMAP command '+upper.split()[0])
            send(tag.encode()+b' OK done\r\n')

class Smtp(socketserver.StreamRequestHandler):
    def handle(self):
        self.wfile.write(b'220 fixture ESMTP\r\n')
        stage=0
        for line in self.rfile:
            if line.startswith(b'EHLO'): reply=b'250-fixture\r\n250 AUTH LOGIN'
            elif line.startswith(b'AUTH LOGIN'): stage=1;reply=b'334 VXNlcm5hbWU6'
            elif stage==1: stage=2; reply=b'334 UGFzc3dvcmQ6'
            elif stage==2: stage=0;time.sleep(.09);reply=b'235 authenticated'
            elif line.startswith((b'MAIL FROM:',b'RCPT TO:')): reply=b'250 ok'
            elif line.startswith(b'DATA'):
                self.wfile.write(b'354 end with dot\r\n')
                with (root/'delivered.eml').open('wb') as output:
                    for part in self.rfile:
                        if part==b'.\r\n':break
                        output.write(part)
                trace(['DELIVERED'])
                reply=b'250 accepted'
            else: return
            self.wfile.write(reply+b'\r\n')

servers = [Server(('127.0.0.1',0), handler) for handler in (Imap,Smtp)]
for server in servers:
    server.socket=tls.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever,daemon=True).start()
(root/'ports').write_text(' '.join(str(s.server_address[1]) for s in servers))
threading.Event().wait()
