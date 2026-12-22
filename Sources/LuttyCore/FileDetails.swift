import CoreImage

package extension CIImage {
    /// The same picture without the details of the file it came from. Core Image carries them through every filter and
    /// writes them into a JPEG or PNG: the location, the camera and the photographer's name.
    var withoutFileDetails: CIImage { settingProperties([:]) }
}
