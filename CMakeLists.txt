cmake_minimum_required(VERSION 3.16)
project(9Pikaso LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_executable(app
    main.cpp
    lib/glad/glad.c
)

target_include_directories(app PRIVATE
    lib/glad
    lib/glfw/include
)

# GLFW 라이브러리 링크 (스샷에 lib-universal 사용 가능)
target_link_directories(app PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/lib-universal
)

target_link_libraries(app PRIVATE
    glfw3
    "-framework Cocoa"
    "-framework IOKit"
    "-framework CoreVideo"
    "-framework OpenGL"
)