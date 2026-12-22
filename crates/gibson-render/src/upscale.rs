//! Final upscale: stretches a frame rendered below window size over the whole surface.
//!
//! The pixel budget and `render_scale` both render fewer pixels than the window has. A native
//! Windows or X11 surface must still be configured at the window's own size: a smaller one is
//! not guaranteed to be stretched, and drivers have been seen to leave the picture in the top
//! left corner. The chain therefore renders into [`Upscaler::view`] and this pass fills the
//! surface from it.

use crate::post::{make_pipeline, sampler_binding, texture_binding};
use crate::shaders;
use crate::util::{self, GpuCensus};

pub struct Upscaler {
    bgl: wgpu::BindGroupLayout,
    pipeline: wgpu::RenderPipeline,
    format: wgpu::TextureFormat,
    source: Source,
}

/// The tests also write known pixels into the source.
const SOURCE_USAGE: wgpu::TextureUsages = wgpu::TextureUsages::RENDER_ATTACHMENT
    .union(wgpu::TextureUsages::TEXTURE_BINDING)
    .union(if cfg!(test) {
        wgpu::TextureUsages::COPY_DST
    } else {
        wgpu::TextureUsages::empty()
    });

/// The render-size texture the chain writes, and the bind group that samples it.
struct Source {
    view: wgpu::TextureView,
    bind_group: wgpu::BindGroup,
    width: u32,
    height: u32,
}

impl Upscaler {
    /// `width`/`height` are the render size; `format` is the surface's, so the chain writes this
    /// texture through the same pipelines it would use for the surface itself.
    pub fn new(
        device: &wgpu::Device,
        sampler: &wgpu::Sampler,
        format: wgpu::TextureFormat,
        width: u32,
        height: u32,
        census: &mut GpuCensus,
    ) -> Upscaler {
        let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("gibson-upscale-bgl"),
            entries: &[
                texture_binding(0, wgpu::ShaderStages::FRAGMENT, true),
                sampler_binding(1, wgpu::ShaderStages::FRAGMENT),
            ],
        });
        let layout = util::pipeline_layout(device, "gibson-upscale-layout", &bgl);
        let pipeline = make_pipeline(device, &layout, "gibson-upscale", shaders::UPSCALE, format);
        let source = Source::new(device, &bgl, sampler, format, width, height, census);
        Upscaler {
            bgl,
            pipeline,
            format,
            source,
        }
    }

    /// Rebuild the source texture if the render size moved; otherwise do nothing.
    pub fn ensure_size(
        &mut self,
        device: &wgpu::Device,
        sampler: &wgpu::Sampler,
        width: u32,
        height: u32,
        census: &mut GpuCensus,
    ) {
        if (self.source.width, self.source.height) != (width, height) {
            self.source = Source::new(
                device,
                &self.bgl,
                sampler,
                self.format,
                width,
                height,
                census,
            );
        }
    }

    /// The render-size target the chain draws into.
    pub fn view(&self) -> &wgpu::TextureView {
        &self.source.view
    }

    /// Fill `target` with the source frame.
    pub fn draw(
        &self,
        encoder: &mut wgpu::CommandEncoder,
        triangle: &wgpu::Buffer,
        target: &wgpu::TextureView,
    ) {
        let mut rp = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
            label: Some("gibson-upscale-pass"),
            color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                view: target,
                depth_slice: None,
                resolve_target: None,
                ops: wgpu::Operations {
                    load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                    store: wgpu::StoreOp::Store,
                },
            })],
            depth_stencil_attachment: None,
            timestamp_writes: None,
            occlusion_query_set: None,
            multiview_mask: None,
        });
        rp.set_pipeline(&self.pipeline);
        rp.set_bind_group(0, &self.source.bind_group, &[]);
        rp.set_vertex_buffer(0, triangle.slice(..));
        rp.draw(0..3, 0..1);
    }
}

impl Source {
    fn new(
        device: &wgpu::Device,
        bgl: &wgpu::BindGroupLayout,
        sampler: &wgpu::Sampler,
        format: wgpu::TextureFormat,
        width: u32,
        height: u32,
        census: &mut GpuCensus,
    ) -> Source {
        let texture = census.create_texture(
            device,
            &wgpu::TextureDescriptor {
                label: Some("gibson-upscale-source"),
                size: wgpu::Extent3d {
                    width,
                    height,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format,
                usage: SOURCE_USAGE,
                view_formats: &[],
                texture_binding_view_dimension: None,
            },
        );
        let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
        let bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("gibson-upscale-bg"),
            layout: bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::TextureView(&view),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::Sampler(sampler),
                },
            ],
        });
        Source {
            view,
            bind_group,
            width,
            height,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::targets::{OffscreenTarget, OFFSCREEN_FORMAT};

    /// A frame at the size the pixel budget picks for 3440x1440 must reach all four corners of
    /// the window, the right way up (issue #11). Skips (and passes) without a GPU adapter.
    #[test]
    fn a_smaller_frame_fills_the_whole_window() {
        const RED: [u8; 4] = [255, 0, 0, 255];
        const GREEN: [u8; 4] = [0, 255, 0, 255];
        const BLUE: [u8; 4] = [0, 0, 255, 255];
        const WHITE: [u8; 4] = [255, 255, 255, 255];
        let (src_w, src_h) = (2586u32, 1083u32);
        let (dst_w, dst_h) = (3440u32, 1440u32);

        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let Ok(adapter) =
            pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions::default()))
        else {
            eprintln!("skipped: no graphics adapter available");
            return;
        };
        let Ok((device, queue)) =
            pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
                required_limits:
                    wgpu::Limits::downlevel_webgl2_defaults().using_resolution(adapter.limits()),
                ..Default::default()
            }))
        else {
            eprintln!("skipped: no graphics device available");
            return;
        };

        let mut census = GpuCensus::default();
        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            ..Default::default()
        });
        // Start at another size so the resize path is what builds the source under test.
        let mut upscaler = Upscaler::new(&device, &sampler, OFFSCREEN_FORMAT, 64, 64, &mut census);
        upscaler.ensure_size(&device, &sampler, src_w, src_h, &mut census);
        let after_resize = census;
        upscaler.ensure_size(&device, &sampler, src_w, src_h, &mut census);
        assert_eq!(census, after_resize, "an unchanged size must not allocate");

        let mut pixels = Vec::with_capacity((src_w * src_h * 4) as usize);
        for y in 0..src_h {
            for x in 0..src_w {
                pixels.extend_from_slice(match (x < src_w / 2, y < src_h / 2) {
                    (true, true) => &RED,
                    (false, true) => &GREEN,
                    (true, false) => &BLUE,
                    (false, false) => &WHITE,
                });
            }
        }
        queue.write_texture(
            upscaler.view().texture().as_image_copy(),
            &pixels,
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(src_w * 4),
                rows_per_image: Some(src_h),
            },
            upscaler.view().texture().size(),
        );

        let target = OffscreenTarget::new(&device, dst_w, dst_h, &mut census);
        let triangle = util::fs_triangle(&device, "test-tri", &mut census);
        let mut encoder = device.create_command_encoder(&Default::default());
        upscaler.draw(&mut encoder, &triangle, &target.view);
        encoder.copy_texture_to_buffer(
            target.texture.as_image_copy(),
            wgpu::TexelCopyBufferInfo {
                buffer: &target.readback,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(target.bytes_per_row),
                    rows_per_image: Some(dst_h),
                },
            },
            target.texture.size(),
        );
        queue.submit(Some(encoder.finish()));
        let slice = target.readback.slice(..);
        slice.map_async(wgpu::MapMode::Read, |r| r.expect("map readback"));
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        let mapped = slice.get_mapped_range().expect("map readback");
        let at = |x: u32, y: u32| {
            let i = (y * target.bytes_per_row + x * 4) as usize;
            [mapped[i], mapped[i + 1], mapped[i + 2], mapped[i + 3]]
        };
        assert_eq!(at(0, 0), RED, "top left");
        assert_eq!(at(dst_w - 1, 0), GREEN, "top right");
        assert_eq!(at(0, dst_h - 1), BLUE, "bottom left");
        assert_eq!(at(dst_w - 1, dst_h - 1), WHITE, "bottom right");
        // The quadrant boundary lands in the middle of the window, so the picture is scaled
        // rather than cropped or offset.
        assert_eq!(at(dst_w / 2 - 4, dst_h / 2 - 4), RED, "left of centre");
        assert_eq!(at(dst_w / 2 + 4, dst_h / 2 + 4), WHITE, "right of centre");
    }
}
