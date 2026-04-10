Output social.gif
Require git
Require gitmetal

Set Framerate 10

Set Theme "GruvboxDarkHard"

Set Width 1280
Set Height 640
Set Padding 10
Set FontSize 22

Set BorderRadius 10
Set Margin 80
Set MarginFill "#5f0f0f"
Set BorderRadius 10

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
