/*
 * does JetPack 6's EGL/GLES (r36.5.2 nvidia-l4t-3d-core) render on the GM20B
 * through our nvgpu, with no display? EGL device platform -> pbuffer -> GLES2: clear, draw a
 * triangle, read pixels back. Built inside /opt/jammy:  gcc -O2 -o egl-probe egl-probe.c -lEGL -lGLESv2
 */
#include <stdio.h>
#include <string.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>

#define CK(c, m) do { if (!(c)) { printf("FAIL: %s (eglGetError 0x%x)\nResult = FAIL\n", m, eglGetError()); return 1; } } while (0)

static GLuint sh(GLenum t, const char *src)
{
	GLuint s = glCreateShader(t); GLint ok = 0;
	glShaderSource(s, 1, &src, NULL); glCompileShader(s); glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
	if (!ok) { char log[512]; glGetShaderInfoLog(s, sizeof(log), NULL, log); printf("shader: %s\n", log); }
	return s;
}

static void sample(const char *what)
{
	static const int pts[][2] = { {2, 2}, {2, 250}, {250, 250}, {128, 20}, {64, 200} };
	unsigned char px[4];
	unsigned int i;

	printf("%-28s", what);
	for (i = 0; i < sizeof(pts) / sizeof(pts[0]); i++) {
		glReadPixels(pts[i][0], pts[i][1], 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
		printf(" (%3d,%3d,%3d)", px[0], px[1], px[2]);
	}
	printf("\n");
}

int main(void)
{
	PFNEGLQUERYDEVICESEXTPROC qd = (void *)eglGetProcAddress("eglQueryDevicesEXT");
	PFNEGLGETPLATFORMDISPLAYEXTPROC gpd = (void *)eglGetProcAddress("eglGetPlatformDisplayEXT");
	EGLDeviceEXT dev[4]; EGLint n = 0, maj, min, nc;
	CK(qd && gpd, "EGL_EXT_device_enumeration/platform_device not available");
	CK(qd(4, dev, &n) && n > 0, "no EGL devices");
	printf("EGL devices: %d\n", n);
	EGLDisplay d = gpd(EGL_PLATFORM_DEVICE_EXT, dev[0], NULL);
	CK(d != EGL_NO_DISPLAY && eglInitialize(d, &maj, &min), "eglInitialize");
	printf("EGL %d.%d, vendor \"%s\"\n", maj, min, eglQueryString(d, EGL_VENDOR));
	const EGLint ca[] = { EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
			      EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE };
	EGLConfig cfg;
	CK(eglChooseConfig(d, ca, &cfg, 1, &nc) && nc == 1, "eglChooseConfig");
	const EGLint sa[] = { EGL_WIDTH, 256, EGL_HEIGHT, 256, EGL_NONE };
	EGLSurface s = eglCreatePbufferSurface(d, cfg, sa);
	CK(s != EGL_NO_SURFACE, "eglCreatePbufferSurface");
	CK(eglBindAPI(EGL_OPENGL_ES_API), "eglBindAPI");
	const EGLint xa[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
	EGLContext c = eglCreateContext(d, cfg, EGL_NO_CONTEXT, xa);
	CK(c != EGL_NO_CONTEXT, "eglCreateContext");
	CK(eglMakeCurrent(d, s, s, c), "eglMakeCurrent");
	printf("GL_VENDOR   %s\nGL_RENDERER %s\nGL_VERSION  %s\n", glGetString(GL_VENDOR), glGetString(GL_RENDERER), glGetString(GL_VERSION));

	GLuint p = glCreateProgram();
	glAttachShader(p, sh(GL_VERTEX_SHADER, "attribute vec2 a; void main(){gl_Position=vec4(a,0.,1.);}"));
	glAttachShader(p, sh(GL_FRAGMENT_SHADER, "precision mediump float; void main(){gl_FragColor=vec4(1.,.5,0.,1.);}"));
	glBindAttribLocation(p, 0, "a"); glLinkProgram(p); glUseProgram(p);
	const GLfloat v[] = { -1, -1, 1, -1, 0, 1 };
	glViewport(0, 0, 256, 256); glClearColor(0, 0, 1, 1); glClear(GL_COLOR_BUFFER_BIT);
	glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, v); glEnableVertexAttribArray(0);
	glDrawArrays(GL_TRIANGLES, 0, 3); glFinish();
	unsigned char mid[4], corner[4];
	glReadPixels(128, 64, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, mid);	/* inside the triangle */
	glReadPixels(2, 250, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, corner);	/* outside: clear colour */
	printf("pixel inside  triangle: %3d %3d %3d (expect 255 128 0)\n", mid[0], mid[1], mid[2]);
	printf("pixel outside triangle: %3d %3d %3d (expect   0   0 255)\n", corner[0], corner[1], corner[2]);
	/* where does the clear go wrong? (the 5 sample points lie outside the triangle) */
	glClearColor(0, 0, 1, 1); glClear(GL_COLOR_BUFFER_BIT); glFinish();
	sample("clear (0,0,1)   expect 0,0,255:");
	glClearColor(0.2f, 0.4f, 0.6f, 1); glClear(GL_COLOR_BUFFER_BIT); glFinish();
	sample("clear (.2,.4,.6) expect 51,102,153:");
	glClearColor(0, 0, 0, 1); glClear(GL_COLOR_BUFFER_BIT); glFinish();
	sample("clear (0,0,0)   expect 0,0,0:");
	{	/* same colour by drawing a full-screen quad instead of clearing */
		const GLfloat q[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
		GLuint p2 = glCreateProgram();
		glAttachShader(p2, sh(GL_VERTEX_SHADER, "attribute vec2 a; void main(){gl_Position=vec4(a,0.,1.);}"));
		glAttachShader(p2, sh(GL_FRAGMENT_SHADER, "precision mediump float; void main(){gl_FragColor=vec4(.2,.4,.6,1.);}"));
		glBindAttribLocation(p2, 0, "a"); glLinkProgram(p2); glUseProgram(p2);
		glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, q); glEnableVertexAttribArray(0);
		glDrawArrays(GL_TRIANGLE_STRIP, 0, 4); glFinish();
		sample("quad (.2,.4,.6)  expect 51,102,153:");
	}
	int ok = mid[0] > 240 && mid[1] > 100 && mid[1] < 150 && mid[2] < 15 && corner[2] > 240 && corner[0] < 15;
	printf("glGetError 0x%x\nResult = %s\n", glGetError(), ok ? "PASS" : "FAIL");
	return !ok;
}
