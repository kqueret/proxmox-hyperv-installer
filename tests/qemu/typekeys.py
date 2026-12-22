import sys
# text -> QEMU sendkey names (US layout, as the installer console uses)
m = {' ':'spc','-':'minus','/':'slash','.':'dot','>':'shift-dot','_':'shift-minus','\n':'ret'}
out=[]
for ch in sys.argv[1]:
    if ch.isalpha(): out.append(('shift-' if ch.isupper() else '')+ch.lower())
    elif ch.isdigit(): out.append(ch)
    else: out.append(m[ch])
print('\n'.join('sendkey '+k for k in out))
