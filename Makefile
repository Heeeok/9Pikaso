CXX      = clang++
CXXFLAGS = -std=c++17 -O2 -Wall -Wextra -arch arm64

INCLUDES = -I lib/glad/include \
           -I lib/glfw/include \
           -I lib/glm \
           -I lib

LDFLAGS  = -L lib/glfw/lib-arm64
LIBS     = -lglfw3 -framework Cocoa -framework OpenGL -framework IOKit \
           -framework CoreVideo -framework CoreFoundation -framework WebKit

SRCS     = main.mm lib/glad/src/glad.c
TARGET   = MathVisualizer

.PHONY: all clean rebuild

all: $(TARGET)

$(TARGET): $(SRCS) config.h cluster_layout.h engFont.h korFont.h numspecFont.h econ_data.h news_data.h
	$(CXX) $(CXXFLAGS) $(INCLUDES) $(LDFLAGS) $(SRCS) $(LIBS) -o $(TARGET)

clean:
	rm -f $(TARGET)

rebuild: clean all
