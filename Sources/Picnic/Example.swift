import AppKit
import PicnicCore

/// Original, typeset spread. The example is local and never goes through the Agent.
@MainActor
enum Example {
    private static func textBox(_ x: CGFloat, _ y: CGFloat, _ columns: Int, _ rows: Int) -> CGRect {
        let w = CGFloat(columns) * 27 + 7
        let h = CGFloat(rows) * 22 + 8
        return CGRect(x: (x - w/2)/960, y: (y - h/2)/660, width: w/960, height: h/660)
    }

    static let lines = [
        Line(1, .right, "上方", "海が見えてきたよ。", "看，能望见海了。", box: textBox(869,129,2,5),
             kana: [["海","うみ"], ["見","み"]],
             romaji: [["海","umi"], ["が","ga"], ["見えて","miete"], ["きた","kita"], ["よ","yo"]]),
        Line(2, .right, "上方", "ほんとだ！", "真的耶！", box: textBox(569,208,1,5),
             romaji: [["ほんと","honto"], ["だ","da"]]),
        Line(3, .right, "下方", "次の駅で降りようか。", "下一站就下车吧？", box: textBox(828,493,2,6),
             kana: [["次","つぎ"], ["駅","えき"], ["降","お"]],
             romaji: [["次","tsugi"], ["の","no"], ["駅","eki"], ["で","de"], ["降りよう","oriyō"], ["か","ka"]]),
        Line(4, .left, "上方", "でも、帰りの電車は？", "可是，回去的电车呢？", box: textBox(382,126,2,6),
             kana: [["帰","かえ"], ["電車","でんしゃ"]],
             romaji: [["でも","demo"], ["帰り","kaeri"], ["の","no"], ["電車","densha"], ["は","wa"]]),
        Line(5, .left, "上方", "まだ間に合うよ。", "还来得及。", box: textBox(91,177,2,4),
             kana: [["間","ま"], ["合","あ"]],
             romaji: [["まだ","mada"], ["間","ma"], ["に","ni"], ["合う","au"], ["よ","yo"]]),
        Line(6, .left, "下方", "あの夏、僕らは遠回りをした。", "那年夏天，我们绕了远路。",
             kind: .narration, box: textBox(383,423,2,7),
             kana: [["夏","なつ"], ["僕","ぼく"], ["遠","とお"], ["回","まわ"]],
             romaji: [["あの","ano"], ["夏","natsu"], ["僕ら","bokura"], ["は","wa"],
                      ["遠回り","tōmawari"], ["を","o"], ["した","shita"]])
    ]

    static let image: CGImage = {
        let ctx = CGContext(data: nil, width: 1920, height: 1320, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.translateBy(x: 0, y: 1320)
        ctx.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        func fill(_ g: CGFloat) { ctx.setFillColor(gray: g, alpha: 1) }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ g: CGFloat = 0.09) {
            fill(g); ctx.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ g: CGFloat) {
            fill(g); ctx.fillEllipse(in: CGRect(x: x-rx, y: y-ry, width: rx*2, height: ry*2))
        }
        func stroke(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ width: CGFloat = 1.5, _ g: CGFloat = 0.1) {
            ctx.setStrokeColor(gray: g, alpha: 1); ctx.setLineWidth(width)
            ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: a, y: b)); ctx.strokePath()
        }
        func panel(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ draw: () -> Void) {
            ctx.saveGState(); ctx.translateBy(x: x, y: y)
            let box = CGRect(x: 0, y: 0, width: w, height: h)
            ctx.clip(to: box)
            rect(0, 0, w, h, 1)
            draw()
            ctx.setLineWidth(5); ctx.setStrokeColor(gray: 0.07, alpha: 1); ctx.stroke(box)
            ctx.restoreGState()
        }
        func sky() {
            for i in 0...145 {
                for j in 0...118 {
                    oval(CGFloat(i*3 + j%2), CGFloat(j*3), 0.86, 0.86, 0.35)
                }
            }
            for j in 0..<2 {
                for i in 0...27 {
                    let x = CGFloat(i*18)
                    let h = 18 + 51 * pow(sin(x/60 + CGFloat(j)), 6)
                    oval(x, CGFloat(121 + j*91) - h/2, 31, h/2 + CGFloat(i%4)*3, 1)
                }
            }
        }
        func pole(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat) {
            ctx.saveGState(); ctx.translateBy(x: x, y: y); ctx.scaleBy(x: scale, y: scale)
            rect(-6, 0, 12, 400); rect(-5, 1, 2, 370, 0.7)
            for i in 0...1 {
                let h = CGFloat(20 + i*32)
                rect(-38, h, 76, 4)
                for a: CGFloat in [-31,-19,19,31] {
                    rect(a,h-10,4,11)
                    stroke(a,h-10,340,h+100+a,1)
                    stroke(a,h-10,-430,h-180+a,1)
                }
            }
            rect(8,75,19,35); rect(10,78,7,29,0.7)
            for i in 1...13 { rect(-7,CGFloat(i*19),14,1,0.8) }
            ctx.restoreGState()
        }
        func bubble(_ x: CGFloat, _ y: CGFloat, _ text: String, box: Bool = false) {
            let columns = text.split(separator: "/")
            let h = CGFloat(columns.map(\.count).max()!) * 22
            let w = CGFloat(columns.count) * 27
            if box {
                rect(x-w/2-12,y-h/2-12,w+24,h+24)
                rect(x-w/2-10,y-h/2-10,w+20,h+20,1)
            } else {
                oval(x,y,w/2+29,h/2+35,0.12); oval(x,y,w/2+27,h/2+33,1)
            }
            for (i, column) in columns.enumerated() {
                for (j, letter) in column.enumerated() {
                    let offset: CGFloat = "、。".contains(letter) ? 9 : 0
                    (String(letter) as NSString).draw(at: CGPoint(x: x+w/2-25-CGFloat(i*27)+offset,
                          y: y-h/2+CGFloat(j*22)-offset), withAttributes: [
                            .font: NSFont(name: "HiraginoSans-W5", size: 20) ?? NSFont.systemFont(ofSize: 20),
                            .foregroundColor: NSColor.black])
                }
            }
        }
        func sea(_ y: CGFloat) {
            rect(0,y,450,300,0.39)
            for i in 0...410 {
                rect(CGFloat((i*173)%440),y+CGFloat((i*i%277)%115),CGFloat((i%23)+3),CGFloat(i%3)+0.3,i%5 == 0 ? 0.2 : 1)
            }
            stroke(0,y,440,y,2)
            for (x,h) in [(152,26),(218,49),(232,32),(184,74)] {
                stroke(CGFloat(x-5),y-CGFloat(h),CGFloat(x),y-CGFloat(h)+4,2)
                stroke(CGFloat(x),y-CGFloat(h)+4,CGFloat(x+8),y-CGFloat(h)-2,2)
            }
        }
        rect(0,0,960,660,1)
        panel(504,32,428,327) {
            sky(); sea(194); pole(310,55,0.62)
            for i in 0...10 { rect(CGFloat(i*45),263,5,90) }
            rect(0,261,450,7); rect(0,288,450,3); rect(0,314,450,13)
            bubble(365,97,"海が見えて/きたよ。"); bubble(65,176,"ほんとだ！")
        }
        panel(504,374,428,254) {
            rect(0,0,428,254,0.16)
            for i in 0...9 { stroke(0,CGFloat(i*6),428,CGFloat(i*7+29),1,0.65) }
            rect(23,48,394,190,1); rect(28,53,384,180)
            panel(35,60,368,165) {
                sky(); sea(98); pole(86,-65,0.85)
                rect(175,0,18,200); rect(177,0,3,200,0.95)
                rect(0,142,400,7)
            }
            for i in 0...4 { stroke(47,205-CGFloat(i*8),147,76-CGFloat(i*8),2,1) }
            bubble(324,119,"次の駅で/降りようか。")
        }
        panel(28,32,428,249) {
            sky(); pole(104,17,0.9)
            // A station clock and its bracket.
            rect(0,114,204,16); rect(143,16,14,224)
            oval(206,112,84,84,0.08); oval(206,112,78,78,0.72)
            oval(206,112,73,73,0.1); oval(206,112,70,70,1)
            for i in 0..<60 {
                let a = CGFloat(i) * .pi / 30
                let r: CGFloat = i%5 == 0 ? 53 : 62
                stroke(206+r*cos(a),112+r*sin(a),206+66*cos(a),112+66*sin(a),i%5 == 0 ? 4 : 1)
            }
            stroke(206,112,168,91,6); stroke(206,112,232,60,4); oval(206,112,6,6,0.1)
            bubble(354,94,"でも、帰りの/電車は？"); bubble(63,145,"まだ間に/合うよ。")
        }
        panel(28,296,428,332) {
            sky(); sea(163)
            rect(0,257,428,90,0.15)
            for i in 0...26 { stroke(CGFloat(i*21),245,CGFloat(i*21-160),332,3,0.6) }
            for i in 0...3 { rect(0,266+CGFloat(i*18),440,3,1) }
            for i in 0...2 { pole(75+CGFloat(i*135),34+CGFloat(i*15),0.6) }
            // Local train.
            rect(-8,140,313,121); rect(0,143,299,103,0.94)
            rect(0,211,301,14); rect(0,229,302,4)
            for i in 0...5 {
                let x = CGFloat(i*38-6)
                rect(x,157,32,45); rect(x+2,159,28,41,0.42)
                rect(x+3,160,26,14,0.12); rect(x+14,159,2,41,1)
                stroke(x+4,195,x+24,169,1,1)
                oval(x,259,9,9,0.08)
            }
            rect(221,150,80,59); rect(226,156,31,45,0.32); rect(263,156,32,45,0.32)
            for x: CGFloat in [235,284] { oval(x,219,6,6,1); oval(x,219,4,4,0.45) }
            rect(107,135,65,6); stroke(109,136,154,107,4); stroke(154,107,119,90,4)
            rect(85,87,61,4); stroke(0,80,430,103,2)
            bubble(355,127,"あの夏、僕らは/遠回りをした。",box:true)
        }
        for i in 0..<21 {
            let x = CGFloat(i)
            rect(480-x,0,1,660,0.8+x/105)
            rect(480+x,0,1,660,0.85+x/140)
        }
        return ctx.makeImage()!
    }()
}
