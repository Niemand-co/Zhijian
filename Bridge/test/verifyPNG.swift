import Foundation
import CoreImage

// Independently decode the Windows bitmap with Apple's QR detector.
let context = CIContext(options: [.useSoftwareRenderer: true])
let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: context,
                          options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
while let line = readLine() {
    guard let bytes = Data(base64Encoded: line), let image = CIImage(data: bytes),
          let result = detector?.features(in: image).first as? CIQRCodeFeature,
          let decoded = result.messageString else { exit(1) }
    print(decoded)
}
