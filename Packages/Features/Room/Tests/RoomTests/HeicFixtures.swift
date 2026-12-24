import Foundation

enum HeicFixture: CaseIterable {
  case located
  case plain
  case large
  case transparent

  func data() throws -> Data {
    let text =
      switch self {
      case .located: Self.locatedText
      case .plain: Self.plainText
      case .large: Self.largeText
      case .transparent: Self.transparentText
      }
    guard let packed = Data(base64Encoded: text.joined()) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return try (packed as NSData).decompressed(using: .zlib) as Data
  }

  private static let locatedText = [
    "lVRdaBxVFD6zs0m3aaxWa7UgcbqJJWqys9lUa5ZsaLJb/+jKkiqktQ/Ozk/24vxc79xkZ6svUpGCohVF",
    "KT60RsEHH9S3tiKJD0JBHwJi8UH0QVBQqUVBC20Yz52ZTNagDx7mzvnOueece+45914AGLJ4h7ZMogOS",
    "Q6yxOmkwh2hWnTw8E+uzux2TaxDTnpZhswQDJTqHTTRkENdCfofBTCvRSTj6F5itJHg7JdxJZzQSewDI",
    "OG5Fwcwkc61FfQy6lBLg72BAIvO7U6UsUndM0Ci1ia5x4rkqM6x7A8cWhsNkI5XtuuHrGEWKE4kkOZYy",
    "fxHKKPJLhOoe8iHdsxllHvpmbhexs6JGLmezD80oc0eOKlt+TOKIXeg+nW40Dgm8zv9Jf16Kbb8aFbHg",
    "/1GfYfqiR9dxFHXKsO7SCOJGm1OBn0O8k2FSiE8JPB/j9wRuxvhcZPP4bBXxl4gVvaUZiH9FPNLs0s93",
    "Ycde0LvbaLpPHBZxRIuhBgR8oGCDBh1QoAHj/2G/L7KvgofWHWDoNw8t4OgzjRoRwUT8CLigQwFGEJeg",
    "iKMk6pzU7+ukfiMbuhPfA1SWwzD8ZEP36DLAx/uxZOc3dMMPAOzYBnDxPNWYlh62jIW9/f19gBuOANyy",
    "ij5P+tZ4Kc6+fwag57sw/GMvwJbXAdZOheG1pTBcexedvwVYccX+dNsm8AUcEDUhPjWTvQtZrL2VMI+L",
    "pW6iJCDRurlcDtkzeLarkoznDT6KPAauwPW1q1cBtslncaO3HZD6pTAUBrKwkMU3QIfewbnBGUnaNHF2",
    "pzL92cuDJ599zTxMFeWp3BLaba1JK82X9uyoixOxm1BHSzsj9T6fkXtefAGFMrG9qGU1iK5C1Lje+5Dv",
    "F9dNSNk68jejkgnpB2SzAjuGljwAGRV/vfHVrNfhHpRykJFuTnx6AU7eBdnkUOyNXLLxdYbMY1EA6Ema",
    "cgz/kf5gbLWu513HSoyBhAsyogj/op8MyoFDxQOm4Gvg+uWgktcMr2mWEQu1mlciE/50JT9XbyhVj5nK",
    "/YVioZif6lMUZRIfkvJs7cHEHaVKvsU5Latqu90utMcLHptXxyYmJtRiSS2VRtFi1O+4XAtGXX8wDrIe",
    "p4aXmBEqHihFyFrTW+CVfD6xiSleiLY87vktj6bLuX4hyryge46aTqtjhaKariIWSqfKVcI7U0ePd44H",
    "i8S2zUl109R6auqm3OKNq8nOp/om1bSKU31Y1fFh6cOln3+7vHzt7eVXLsyd80+Er67ywTPs04vBT6vW",
    "nW+cfmv1ygf+N7s+P72yKN+oG/t+2fU3",
  ]

  private static let plainText = [
    "lVNdSBRRFD53x5817ccy+yFsxCUktvAP9CXQ1eiHFhYt0HppnB/30uzubWY0pV7CiKAooyCkh8yCHnqo",
    "3rSItYdAqIeFSnqIeiuoKCkoQWU6Z2Z1N6GHDnM43z3nO/fOPedcAAgZzpCI61wFlAQ36qM8ZiW4YkT5",
    "/ojvl14ndEcBX6rjmmllMQiuOrBCQhpPGmi3aZZuZH0MtazfMuUsXiO4k1iOtHA/AyCAuhEXeiAbiw+o",
    "9ZDnZETZO8g9+laeO2GNqtkqBhllBX5zYQm0M1yoKbQhNWVawkohO7BZEcIsoMsmHatzX0Tu7jkqF3/0",
    "M0kU1RZtsdghwkv2b/k143Nf7aK94P9klabbVOwF1DpVWFhAFkYcO+UIwmcQV1j4U4hHCPf5+C7hXh9P",
    "eJzDne2IXyKW1biiIf6KONyb5+/LwwmzX83vh5480kX7UK+gAzjYIMAEBYZAhhg0/oPf5PHbIYXsIbAw",
    "rw/i4GBOG3poBx3xAUiCCrshjLgB6lAbqM7Z+r3J1i+c8w1/ANiTdl33Sc53MA3wqBlLNpnz1bYAlJcC",
    "TE8KxfKHUqLJMbC3P+4BrO4B2JDBnGO20djg/31ZBKDwvev+3AFQfA1gccR158ddd/EOJr8DmErS/VTT",
    "5PACWqkm3BZ69u60prNLuJVy6Kh1gg9y79xgMIjmJA5pO5Nw3uChl1E1CwuLc3MApdIYXnRTKytjrksE",
    "iRgSfVUidBtjNRHGVgTGKuS2Z5dqLpy+qncJWT4eHEdeSQeb6r1YXR6lidjCRUJZ7gwrOhuQCs+fo9Zz",
    "M+W1rAO8p+A1roCGq9l7WrSiPw4RTmjK0ts9gVrkv6poFHbiKgiMrfcKy6BoeXQba9mD8c/fv6Xnb6Yv",
    "P+6esIfdKxmn5pb1dHrwU8bYfn30Rmb2vv228vno1IC0VtWavlT+AQ==",
  ]

  private static let largeText = [
    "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",
  ]

  private static let transparentText = [
    "Y2Bg0EgrqSzISM1MZgCC3Mw0Q99MD1ffzICi3MzENCDbCSLH1JibWpLIAAGKGSk5RVA2Q0FmcgkDGlBJ",
    "ycxLA9IyKUWpaVAxRiDmKS3KUYCy+QoyS3LhMhaZEB1Am4BYFMhJZYLKZZQlGzIgCTKClMAEpTIRNvAl",
    "llbkACUZQboYl2QWFBUA6erMguR8oKxwcn5OUV5yTgVQBRMDWwPIOck5OZkMpxkcgGyRzOKCVKhBIL4C",
    "EHNmFuWD/SZQkFmRCWIwc3BwMIDdDuEzgnjmQHudQbzSojyr3ILUdKuM1LJkKyMDQ1MroFRmihXYqTxA",
    "zOHHuJSFgfEfyIZCoB+cGZmBbmTYALZW7gPDn78/fjAwcDMvAHpB3IGRh/H/f5ACZpAKZhCSK1BZCJRT",
    "dmJkRJNYIKLgeLBHuaN6YmpwgYJCAscioDpOF8YDSd2Kgr4T4BaygJy8/wTMwj8YFoIUMINVAA2WE2dy",
    "gFmIKnEgoJGdmUfgEes716m+BxoaGhRgFiZeOuESnAI0XzGzIBeWZoDRwtbIxMza0cLAxMrM1t7ZAhTU",
    "yczJByc8F7ACBnB8M+0E0lbgdADifQbSmiB2bkoiLKEVA7GZBuP6Re/ev9v/59z6F9emrbZ58P8xg6xm",
    "+uPLnv0yP3zEpiyYOf3CR7ZQ3RVnIueuf3/Bmu2D7enlDUCdqkCdrlO62RPtu2/HbP//ja2TWf1PY+TO",
    "p3rLt/wP2uZ0w2n1RtsDAA==",
  ]
}
