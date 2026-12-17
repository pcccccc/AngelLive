//
//  Common.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/11/14.
//

import Foundation
import CoreImage.CIFilterBuiltins
import UIKit
import AngelLiveDependencies
import AngelLiveCore

struct SimpleLiveNotificationNames {
    static let playerEndPlay = Notification.Name("SimpleLive.Player.End.Play")
    static let favoriteRefresh = Notification.Name("SimpleLive.Favorite.Refresh")
    static let navigateToSettings = Notification.Name("SimpleLive.Navigate.ToSettings")
}

class Common {
    
    /**
     字典转换成Data
     
     - Parameters: jsonDic
     
     - Returns: Data or Nil
     */
    public class func jsonToData(jsonDic:Dictionary<String, Any>) -> Data? {
        if (!JSONSerialization.isValidJSONObject(jsonDic)) {
            
            Logger.warning("is not a valid json object", category: .general)
            
            return nil
        }
        //利用自带的json库转换成Data
        //如果设置options为JSONSerialization.WritingOptions.prettyPrinted，则打印格式更好阅读
        let data = try? JSONSerialization.data(withJSONObject: jsonDic, options: [])
        //Data转换成String打印输出
        let str = String(data:data!, encoding: String.Encoding.utf8)
        //输出json字符串
        Logger.debug("Json Str:\(str!)", category: .general)
        return data
    }
    
    
    /**
     生成二维码
     
     - Parameters: String
     
     - Returns: 二维码图片
     */
    public class func generateQRCode(from string: String) -> UIImage {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        let transform = CGAffineTransform(scaleX: 10, y: 10)
        if let outputImage = filter.outputImage?.transformed(by: transform) {
            if let cgimg = context.createCGImage(outputImage, from: outputImage.extent) {
                return UIImage(cgImage: cgimg)
            }
        }
        return UIImage(systemName: "xmark.circle") ?? UIImage()
    }
    
    // 同步和精简版调用时显式保留原来的主网口选址。
    public nonisolated class func getWiFiIPAddress(includeLANFallback: Bool = true) -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(firstAddr) }

        var primaryAddress: String?
        var fallbackAddress: String?
        for ifptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ifptr.pointee
            guard let socket = interface.ifa_addr, socket.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            let primary = name == "en0" || name == "en1"
            if includeLANFallback {
                // 只允许物理网口和网桥，排除 utun、awdl、llw、lo、ap 等虚拟接口。
                let flags = interface.ifa_flags
                guard name.hasPrefix("en") || name.hasPrefix("bridge"),
                      flags & UInt32(IFF_UP) != 0, flags & UInt32(IFF_RUNNING) != 0,
                      flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            } else if !primary {
                continue
            }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(socket, socklen_t(socket.pointee.sa_len), &hostname,
                              socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let bytes = hostname.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let address = String(decoding: bytes, as: UTF8.self)
            if includeLANFallback {
                guard !address.hasPrefix("127."), !address.hasPrefix("169.254.") else { continue }
            }
            if primary {
                primaryAddress = address
            } else if fallbackAddress == nil {
                fallbackAddress = address
            }
        }
        return primaryAddress ?? fallbackAddress
    }

    public nonisolated class func hostName() -> String? {
        let ptr = UnsafeMutablePointer<CChar>.allocate(capacity: Int(MAXHOSTNAMELEN))
        let ret = gethostname(ptr, Int(MAXHOSTNAMELEN))
        var name: String?
        if ret == 0 {
            name = String(cString: ptr)
        }
        ptr.deallocate()
        return name
    }

    class func getImage(_ liveType: LiveType) -> String {
        guard let platform = SandboxPluginCatalog.platform(for: liveType) else {
            return "live_card_default"
        }
        return "live_card_\(platform.pluginId)"
    }
}
