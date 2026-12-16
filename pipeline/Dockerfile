# Image providing colmap + OpenMVS binaries on PATH. CPU-capable; add --gpus all for CUDA
# only if you rebuild on a CUDA base (swap the FROM below for nvidia/cuda:12.x-devel-ubuntu24.04
# and build colmap/openmvs with CUDA). UNTESTED - first build will likely need tweaks.
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      colmap git cmake build-essential ca-certificates python3-dev python3-pybind11 pybind11-dev \
      libboost-all-dev libnanoflann-dev nlohmann-json3-dev libceres-dev libgflags-dev libgoogle-glog-dev libsuitesparse-dev libtinyxml2-dev \
      libopencv-dev libgmp-dev libmpfr-dev libeigen3-dev libglew-dev libglfw3-dev libjpeg-dev libpng-dev libtiff-dev \
    && rm -rf /var/lib/apt/lists/*
# OpenMVS master needs CGAL 6 (apt has 5.6); header-only so just install headers
RUN git clone --depth 1 --branch v6.0.1 https://github.com/CGAL/cgal.git /src/cgal \
 && cmake -S /src/cgal -B /build/cgal -DCMAKE_BUILD_TYPE=Release && cmake --install /build/cgal \
 && rm -rf /src /build
# halfmesh deps not in apt: tinyply (built), fast_float + BS_thread_pool (headers)
RUN git clone --depth 1 https://github.com/ddiakopoulos/tinyply.git /src/tinyply \
 && cmake -S /src/tinyply -B /build/tinyply -DCMAKE_BUILD_TYPE=Release -DSHARED_LIB=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
 && cmake --build /build/tinyply -j"$(nproc)" && cmake --install /build/tinyply \
 && git clone --depth 1 https://github.com/fastfloat/fast_float.git /src/ff \
 && cp -r /src/ff/include/fast_float /usr/local/include/ \
 && git clone --depth 1 https://github.com/bshoshany/thread-pool.git /src/bs \
 && cp /src/bs/include/BS_thread_pool.hpp /usr/local/include/ \
 && git clone --depth 1 --branch v2.9.7 https://github.com/syoyo/tinygltf.git /src/tg \
 && cp /src/tg/tiny_gltf.h /src/tg/json.hpp /src/tg/stb_image.h /src/tg/stb_image_write.h /usr/local/include/ \
 && rm -rf /src /build
RUN git clone --depth 1 https://github.com/cdcseacave/halfmesh.git /src/halfmesh \
 && cmake -S /src/halfmesh -B /build/halfmesh -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DHALFMESH_BUILD_TESTS=OFF \
        -DHALFMESH_BUILD_TOOLS=OFF -DHALFMESH_BUILD_PYTHON=OFF -DHALFMESH_BUILD_PERF=OFF \
        -DHALFMESH_BUILD_CROSSCHECKS=OFF -DHALFMESH_BUILD_BENCH=OFF \
 && cmake --build /build/halfmesh -j"$(nproc)" && cmake --install /build/halfmesh
RUN git clone --depth 1 --recurse-submodules https://github.com/cdcseacave/openMVS.git /src/openMVS \
 && sed -i 's/cv::IMWRITE_JPEGXL_QUALITY/64/' /src/openMVS/libs/Common/Types.inl \
 && cmake -S /src/openMVS -B /build/openMVS -DCMAKE_BUILD_TYPE=Release -DOpenMVS_USE_CUDA=OFF -DOpenMVS_USE_PYTHON=OFF -DOpenMVS_BUILD_VIEWER=OFF -DOpenMVS_ENABLE_TESTS=OFF -DOpenMVS_USE_BREAKPAD=OFF \
        -DVCG_ROOT=/src/openMVS/libs/VCG \
 && cmake --build /build/openMVS -j"$(nproc)" && cmake --install /build/openMVS \
 && rm -rf /src /build
ENV PATH="/usr/local/bin/OpenMVS:${PATH}"
ENV LD_LIBRARY_PATH="/usr/local/lib/OpenMVS:/usr/local/lib"

# preview renderer (software GL); pyrender installed --no-deps because it pins an ancient networkx
RUN apt-get update && apt-get install -y --no-install-recommends python3-pip libosmesa6 libglu1-mesa \
 && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir --break-system-packages trimesh numpy pillow scipy six imageio freetype-py pyglet networkx "pyopengl==3.1.7" \
 && pip install --no-cache-dir --break-system-packages --no-deps pyrender
COPY render_preview.py clean_mesh.py coverage.py glb_util.py slim_glb.py export_obj.py /opt/mesh/
