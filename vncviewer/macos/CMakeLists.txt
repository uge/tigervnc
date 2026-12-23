# Native viewer for macOS. This shares everything that isn't about the
# user interface with the viewer used on other platforms.

add_executable(vncviewer
  app.mm
  CConn.mm
  ConnectWindow.mm
  CpuRenderer.mm
  Framebuffer.cxx
  KeyboardGrab.mm
  Keychain.mm
  MetalRenderer.mm
  Monitors.mm
  Prompts.mm
  RemoteView.mm
  Scaler.cxx
  ServerKey.cxx
  SessionWindow.mm
  SettingsWindow.mm
  ZoomParameter.cxx
  ../EmulateMB.cxx
  ../KeyboardMacOS.mm
  ../ShortcutHandler.cxx
  ../keysym2ucs.c
  ../osx_to_qnum.c
  ../parameters.cxx)

set_source_files_properties(
  app.mm CConn.mm ConnectWindow.mm CpuRenderer.mm KeyboardGrab.mm
  Keychain.mm MetalRenderer.mm Monitors.mm Prompts.mm RemoteView.mm SessionWindow.mm SettingsWindow.mm
  PROPERTIES COMPILE_OPTIONS "-fobjc-arc")

target_include_directories(vncviewer SYSTEM PUBLIC ${Intl_INCLUDE_DIR})
target_include_directories(vncviewer PUBLIC ${CMAKE_SOURCE_DIR}/common)
target_link_libraries(vncviewer core rfb network rdr ${Intl_LIBRARIES})
target_link_libraries(vncviewer
  "-framework Cocoa" "-framework Carbon" "-framework IOKit"
  "-framework IOSurface" "-framework Metal" "-framework QuartzCore"
  "-framework Security" "-framework UniformTypeIdentifiers")

install(TARGETS vncviewer DESTINATION ${CMAKE_INSTALL_FULL_BINDIR})
install(FILES ../vncviewer.man DESTINATION ${CMAKE_INSTALL_FULL_MANDIR}/man1 RENAME vncviewer.1)
