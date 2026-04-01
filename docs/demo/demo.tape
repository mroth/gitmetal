Output demo.gif
Require git
Require gitmetal

Set Framerate 10

Hide
Type "cd $DEMO_REPO && clear"
Enter
Show

Type "gitmetal --write deadface"
Enter
Wait+Screen /amended HEAD/
Sleep 0.25s

Type "git rev-parse --short=12 HEAD"
Enter
Sleep 5s
