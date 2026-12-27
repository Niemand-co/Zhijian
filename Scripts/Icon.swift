import AppKit

let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = context
let bounds = NSRect(x:0, y:0, width:1024, height:1024)
NSGradient(starting: NSColor(red:0.05,green:0.18,blue:0.58,alpha:1),
           ending: NSColor(red:0.29,green:0.68,blue:1,alpha:1))!.draw(in:bounds,angle:72)
let path = NSBezierPath(roundedRect: NSRect(x:163,y:250,width:698,height:554), xRadius:174,yRadius:174)
NSColor.white.setFill()
path.fill()
let tip = NSBezierPath()
tip.move(to: NSPoint(x:254,y:315))
tip.curve(to:NSPoint(x:218,y:159),controlPoint1:NSPoint(x:276,y:217),controlPoint2:NSPoint(x:215,y:173))
tip.curve(to:NSPoint(x:448,y:293),controlPoint1:NSPoint(x:286,y:161),controlPoint2:NSPoint(x:405,y:207))
tip.fill()
let ink = NSBezierPath()
ink.move(to:NSPoint(x:281,y:480))
ink.curve(to:NSPoint(x:522,y:502),controlPoint1:NSPoint(x:514,y:808),controlPoint2:NSPoint(x:589,y:715))
ink.curve(to:NSPoint(x:747,y:560),controlPoint1:NSPoint(x:444,y:327),controlPoint2:NSPoint(x:608,y:359))
ink.lineWidth=69
ink.lineCapStyle = .round
NSColor(red:0.11,green:0.39,blue:0.92,alpha:1).setStroke()
ink.stroke()
context.flushGraphics()
try bitmap.representation(using:.png,properties:[:])!.write(to: URL(fileURLWithPath:"iPadCanvas/Assets.xcassets/AppIcon.appiconset/Icon.png"))
