# Simon iPad Cydia Repo

Cydia APT repository (`iphoneos-arm`, iOS 8.4 32-bit):
`https://ntdat911.github.io/simonipad/`

## Thêm app mới
1. Chép file `.deb` (nén `gzip`, `Architecture: iphoneos-arm`) vào thư mục `debs/`.
2. `git add debs && git commit -m "Add app" && git push`
3. GitHub Actions tự cập nhật `Packages.bz2` + `Release` lên nhánh `gh-pages`.
4. Mở Cydia trên iPad -> **Refresh**.
