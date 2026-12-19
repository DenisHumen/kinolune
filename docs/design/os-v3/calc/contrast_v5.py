# v5: фигуры статуса на стекле группы Б под наведением (текст 8 %) и на выделении (16 %)
def lin(c):
    c/=255
    return c/12.92 if c<=0.03928 else ((c+0.055)/1.055)**2.4
def L(rgb): return 0.2126*lin(rgb[0])+0.7152*lin(rgb[1])+0.0722*lin(rgb[2])
def cr(a,b):
    la,lb=L(a),L(b)
    if la<lb: la,lb=lb,la
    return (la+0.05)/(lb+0.05)
def h(s): s=s.lstrip('#'); return tuple(int(s[i:i+2],16) for i in (0,2,4))
def over(top,a,bot): return tuple(top[i]*a+bot[i]*(1-a) for i in range(3))
W=(255,255,255); T=h('F4F4F5'); G=h('808080'); C=h('141416'); S=h('040406')
figs=[('ok','7FBF8E'),('warn','D9B36A'),('err','E07A7A'),('run96','96969C'),('T','F4F4F5')]
def row(name,s): print('%-34s'%name,' '.join('%s %.2f'%(n,cr(h(c),s)) for n,c in figs))
for bk,bn in [(W,'white'),(T,'F4F4F5'),(G,'808080')]:
    for a,an in [(.76,'chrome'),(.82,'dense')]:
        s=over(C,a,bk); row('%s/%s rest'%(an,bn),s); row('%s/%s +hov8'%(an,bn),over(T,.08,s))
    for sc,sn in [(.64,'scrim')]:
        s=over(C,.82,over(S,sc,bk)); row('dense/scrim/%s rest'%bn,s)
        row('dense/scrim/%s +hov8'%bn,over(T,.08,s)); row('dense/scrim/%s +sel16'%bn,over(T,.16,s))
# заливка состояния 16 % на стекле группы Б без затемнения и второй уровень текста под наведением
for bk,bn in [(W,'white'),(T,'F4F4F5')]:
    for a,an in [(.76,'chrome'),(.82,'dense')]:
        s=over(C,a,bk); row('%s/%s +sel16'%(an,bn),over(T,.16,s))
        for f,fn in [(.08,'hov8'),(.16,'sel16')]:
            print('  C7C7CC %s/%s +%s %.2f'%(an,bn,fn,cr(h('C7C7CC'),over(T,f,s))))
