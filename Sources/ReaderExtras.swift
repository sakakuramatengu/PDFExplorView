import SwiftUI
import UIKit
import PDFKit

@MainActor
final class ReaderImageOptions: ObservableObject {
    @Published var trim = false
    @Published var zoom: CGFloat = 1
    @Published var rotation = 0
}

struct EnhancedImagePage: View {
    let image: UIImage
    @ObservedObject var options: ReaderImageOptions
    @State private var cropped: UIImage?
    @State private var startZoom: CGFloat = 1
    var body: some View {
        Image(uiImage: options.trim ? (cropped ?? image) : image)
            .resizable().scaledToFit()
            .rotationEffect(.degrees(Double(options.rotation)))
            .scaleEffect(options.zoom)
            .clipped()
            .gesture(MagnificationGesture().onChanged { factor in
                options.zoom = min(4,max(1,startZoom * factor))
            }.onEnded { _ in startZoom = options.zoom })
            .onAppear { startZoom = options.zoom }
            .task(id: options.trim) {
                if options.trim { cropped = Self.crop(image) } else { cropped = nil }
            }
    }
    private static func crop(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage, image.imageOrientation == .up else { return nil }
        let w = 96, h = 96
        var pixels = [UInt8](repeating: 255, count: w*h*4)
        let ok = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.setFillColor(UIColor.white.cgColor); ctx.fill(CGRect(x:0,y:0,width:w,height:h))
            ctx.draw(cg, in: CGRect(x:0,y:0,width:w,height:h)); return true
        }
        guard ok else { return nil }
        var left=w, right=0, top=h, bottom=0
        for y in 0..<h { for x in 0..<w {
            let j=(y*w+x)*4
            if min(pixels[j],min(pixels[j+1],pixels[j+2])) < 225 {
                left=min(left,x); right=max(right,x); top=min(top,y); bottom=max(bottom,y)
            }
        } }
        guard right > left, bottom > top else { return nil }
        // Conservative padding and limit removal to 15% on each edge.
        left=max(0,min(14,left-2)); top=max(0,min(14,top-2))
        right=min(w-1,max(w-15,right+2)); bottom=min(h-1,max(h-15,bottom+2))
        let rect=CGRect(x:CGFloat(left)*CGFloat(cg.width)/CGFloat(w),y:CGFloat(top)*CGFloat(cg.height)/CGFloat(h),width:CGFloat(right-left+1)*CGFloat(cg.width)/CGFloat(w),height:CGFloat(bottom-top+1)*CGFloat(cg.height)/CGFloat(h)).integral
        guard let result=cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: result)
    }
}

struct BookmarkScreen: View {
    let page: Int
    @State var bookmarks: [PageBookmark]
    let onSave: ([PageBookmark]) -> Void
    let onJump: (Int) -> Void
    @State private var note = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("現在のページ：\(page+1)") {
                    TextField("メモ（任意）", text: $note)
                    Button("しおりを追加") { bookmarks.append(PageBookmark(page: page,note: note)); onSave(bookmarks); note = "" }
                }
                ForEach(bookmarks) { mark in
                    Button { dismiss(); onJump(mark.page) } label: {
                        VStack(alignment: .leading) { Text("\(mark.page+1)ページ"); Text(mark.note).font(.caption) }
                    }
                }.onDelete { offsets in bookmarks.remove(atOffsets: offsets); onSave(bookmarks) }
            }.navigationTitle("しおり").toolbar { Button("閉じる") { dismiss() } }
        }
    }
}

@MainActor
struct ReaderThumbnailScreen: View {
    let item: ReaderItem
    let onJump: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))]) {
                    ForEach(0..<item.pageCount,id: \.self) { index in
                        Button { dismiss(); onJump(index) } label: { ReaderThumbnail(item: item,index:index) }
                    }
                }.padding()
            }.navigationTitle("ページ一覧").toolbar { Button("閉じる") { dismiss() } }
        }
    }
}

@MainActor
private struct ReaderThumbnail: View {
    let item: ReaderItem
    let index: Int
    @State private var image: UIImage?
    var body: some View {
        VStack {
            if let image { Image(uiImage:image).resizable().scaledToFit().frame(height:100) }
            else { ProgressView().frame(height:100) }
            Text("\(index+1)").font(.caption)
        }.task {
            if let page = item.document?.page(at:index) { image = page.thumbnail(of:CGSize(width:100,height:140),for:.cropBox) }
            else if let book = item.imageBook, case .success(let value) = await book.load(index), !Task.isCancelled {
                let size = CGSize(width:100,height:140)
                image = UIGraphicsImageRenderer(size:size).image { _ in
                    let scale = min(size.width/value.size.width,size.height/value.size.height)
                    let w=value.size.width*scale, h=value.size.height*scale
                    value.draw(in:CGRect(x:(size.width-w)/2,y:(size.height-h)/2,width:w,height:h))
                }
            }
        }
    }
}
