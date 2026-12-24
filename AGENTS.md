# 프로젝트 작업 지침

- 코드 변경을 마칠 때마다 릴리스 앱 번들 `build/PDFEditor.app`을 갱신하고 `/Applications/PDFEditor.app`에도 설치합니다.
- 기본적으로 `./build_app.sh`를 실행합니다. 빌드 오류가 발생하면 원인을 확인하고 앱 번들 갱신과 설치를 완료합니다.
- 상세 툴바(`DetailToolbar`)에 버튼을 추가하거나 크기를 바꾸면 필요한 최소 너비 `DetailToolbar.minWidth`도 함께 맞춥니다. 이 값이 커지면 창 최소 너비 `ContentView.minWidth`와 주석 목록이 열렸을 때의 너비(`minWindowWidth`)도 같은 만큼 늘립니다. 최소 너비가 부족하면 `OutlineTests.testToolbarFitsMinimumWidth`가 실패합니다.
