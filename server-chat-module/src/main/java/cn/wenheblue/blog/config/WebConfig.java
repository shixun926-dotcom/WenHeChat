package cn.wenheblue.blog.config;

import org.springframework.context.annotation.Configuration;
import org.springframework.web.servlet.config.annotation.CorsRegistry;
import org.springframework.web.servlet.config.annotation.WebMvcConfigurer;

@Configuration
public class WebConfig implements WebMvcConfigurer {

    @Override
    public void addCorsMappings(CorsRegistry registry) {
        for (String path : new String[]{"/api/chat/**", "/api/auth/**"}) {
            registry.addMapping(path)
                    .allowedOrigins("https://chat-desktop.invalid", "https://wenheblue.cn",
                            "https://www.wenheblue.cn", "http://localhost:5173", "http://127.0.0.1:5173",
                            "http://localhost:4173", "http://127.0.0.1:4173")
                    .allowedMethods("GET", "POST", "DELETE", "OPTIONS")
                    .allowedHeaders("*").maxAge(3600);
        }
        registry.addMapping("/api/**")
                .allowedOriginPatterns(
                        "http://localhost:5173", "http://127.0.0.1:5173",
                        "http://localhost:4173", "http://127.0.0.1:4173",
                        "https://wenheblue.cn", "https://www.wenheblue.cn")
                .allowedMethods("GET", "POST", "OPTIONS")
                .allowedHeaders("*")
                .maxAge(3600);
    }
}
